// GApplication delivers command-line opens to the primary process over the
// session bus. Buffer cold-start requests until the matching Dart inbox is ready.
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#include <cstring>
#include <vector>

namespace {
struct Inbox {
  const char* method;
  FlMethodChannel* channel = nullptr;
  bool ready = false;
  std::vector<FlValue*> held;

  explicit Inbox(const char* name) : method(name) {}

  ~Inbox() {
    for (auto* value : held) fl_value_unref(value);
    if (channel) {
      fl_method_channel_set_method_call_handler(channel, nullptr, nullptr, nullptr);
      g_object_unref(channel);
    }
  }
  void send(FlValue* payload) {
    if (!ready) {
      held.push_back(fl_value_ref(payload));
      return;
    }
    fl_method_channel_invoke_method(channel, method, payload, nullptr, nullptr, nullptr);
    if (g_getenv("DSH_GO_FRAME_REPORT")) g_print("DSH_INBOX %s\n", method);
  }
  static void receive(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto* inbox = static_cast<Inbox*>(data);
    if (strcmp(fl_method_call_get_name(call), "ready") != 0) {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    inbox->ready = true;
    g_autoptr(FlValue) ok = fl_value_new_bool(TRUE);
    fl_method_call_respond_success(call, ok, nullptr);
    for (auto* value : inbox->held) {
      inbox->send(value);
      fl_value_unref(value);
    }
    inbox->held.clear();
  }
  void setup(FlBinaryMessenger* messenger, const char* name) {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel = fl_method_channel_new(messenger, name, FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel, receive, this, nullptr);
  }
};

struct Intake {
  Inbox links{"link"}, share{"share"}, shortcuts{"entry"};
};
}  // namespace

void phone_intake_install(GApplication* app, FlView* view) {
  auto* intake = new Intake();
  auto* messenger = fl_engine_get_binary_messenger(fl_view_get_engine(view));
  intake->links.setup(messenger, "dsh/links");
  intake->share.setup(messenger, "dsh/share");
  intake->shortcuts.setup(messenger, "dsh/shortcuts");
  g_object_set_data_full(G_OBJECT(app), "phone-intake", intake, [](gpointer p) {
    delete static_cast<Intake*>(p);
  });
}

void phone_open(GApplication* app, GFile** files, gint count, const gchar* hint) {
  g_application_activate(app);
  auto* inbox = static_cast<Intake*>(g_object_get_data(G_OBJECT(app), "phone-intake"));
  if (!inbox) return;
  if (g_strcmp0(hint, "new-chat") == 0) {
    g_autoptr(FlValue) entry = fl_value_new_map();
    fl_value_set_string_take(entry, "kind", fl_value_new_string("new"));
    inbox->shortcuts.send(entry);
    return;
  }
  g_autoptr(FlValue) batch = fl_value_new_map();
  g_autoptr(FlValue) list = fl_value_new_list();
  g_autoptr(FlValue) skipped = fl_value_new_list();
  g_autofree gchar* cache = g_build_filename(g_get_user_cache_dir(), "incoming", nullptr);
  gint64 total = 0;
  for (int i = 0; i < count; ++i) {
    auto* file = files[i];
    if (g_file_has_uri_scheme(file, "dshgo")) {
      g_autofree gchar* uri = g_file_get_uri(file);
      // Desktop page links may navigate, never execute actions or send messages.
      if (!g_str_has_prefix(uri, "dshgo://open/")) continue;
      g_autoptr(FlValue) payload = fl_value_new_map();
      fl_value_set_string_take(payload, "uri", fl_value_new_string(uri));
      inbox->links.send(payload);
      continue;
    }
    if (!g_file_is_native(file)) continue;
    g_autoptr(GFileInfo) info = g_file_query_info(
        file, "standard::type,standard::name,standard::size,standard::content-type",
        G_FILE_QUERY_INFO_NOFOLLOW_SYMLINKS, nullptr, nullptr);
    if (!info || g_file_info_get_file_type(info) != G_FILE_TYPE_REGULAR) continue;
    g_autofree gchar* path = g_file_get_path(file);
    const char* name = g_file_info_get_name(info);
    if (!path || !name || !g_utf8_validate(path, -1, nullptr)) continue;
    // ComposeRequest consumes and unlinks its input. Never hand it a user's
    // original path. Keep copies flat so unlinking them leaves no directories.
    const auto size = g_file_info_get_size(info);
    auto skip = [&](const char* reason) {
      auto* failed = fl_value_new_map();
      fl_value_set_string_take(failed, "reason", fl_value_new_string(reason));
      fl_value_set_string_take(failed, "name", fl_value_new_string(name));
      fl_value_append_take(skipped, failed);
    };
    // Same limits as state/attachments.dart.
    if (fl_value_get_length(list) >= 9) {
      skip("too_many");
      continue;
    }
    if (size > 200 * 1024 * 1024 || total + size > 400 * 1024 * 1024) {
      skip("too_large");
      continue;
    }
    g_autofree gchar* uuid = g_uuid_string_random();
    const char* dot = strrchr(name, '.');
    g_autofree gchar* leaf = g_strconcat(uuid, dot && strlen(dot) < 32 ? dot : "", nullptr);
    g_autofree gchar* copy = g_build_filename(cache, leaf, nullptr);
    g_autoptr(GFile) local = g_file_new_for_path(copy);
    if (g_mkdir_with_parents(cache, 0700) != 0 ||
        !g_file_copy(file, local, G_FILE_COPY_NONE, nullptr, nullptr, nullptr, nullptr)) {
      skip("unreadable");
      continue;
    }
    total += size;
    auto* item = fl_value_new_map();
    fl_value_set_string_take(item, "path", fl_value_new_string(copy));
    fl_value_set_string_take(item, "name", fl_value_new_string(name));
    fl_value_set_string_take(item, "size", fl_value_new_int(g_file_info_get_size(info)));
    const auto* mime = g_file_info_get_content_type(info);
    if (mime) fl_value_set_string_take(item, "mime", fl_value_new_string(mime));
    fl_value_append_take(list, item);
  }
  if (fl_value_get_length(list) || fl_value_get_length(skipped)) {
    fl_value_set_string(batch, "files", list);
    fl_value_set_string(batch, "skipped", skipped);
    inbox->share.send(batch);
  }
}

bool phone_forward(GApplication* app, gchar** args) {
  if (!args || !args[0]) return false;
  const bool new_chat = !strcmp(args[0], "--new-chat");
  if (!new_chat && strcmp(args[0], "--open")) return false;
  g_autoptr(GPtrArray) list = g_ptr_array_new_with_free_func(g_object_unref);
  if (new_chat) {
    g_ptr_array_add(list, g_file_new_for_uri("dshgo://open/chat"));
  } else {
    for (auto** arg = args + 1; *arg; ++arg) {
      if (g_str_has_prefix(*arg, "dshgo://open/") || g_path_is_absolute(*arg) ||
          g_str_has_prefix(*arg, "file:///")) {
        g_ptr_array_add(list, g_file_new_for_commandline_arg(*arg));
      }
    }
  }
  if (list->len == 0) return false;
  g_application_open(app, reinterpret_cast<GFile**>(list->pdata), list->len, new_chat ? "new-chat" : "");
  return true;
}
