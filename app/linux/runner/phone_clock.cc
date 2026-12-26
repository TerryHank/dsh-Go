// The mobile runner supplies the Flutter embedder's vsync callback before the
// first view is realized. No timer runs unless Flutter requests a new frame.
#include <flutter_linux/flutter_linux.h>
#include "phone_engine_decl.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <memory>

namespace {
struct Clock {
  FlutterEngineInitializeFnPtr initialize;
  gint64 previous = 0;
  std::atomic<gint64> period{16666667};
  GtkWidget* window = nullptr;
  bool full = true;
  bool motion = false;
  bool automatic = false;
  bool report = false;
  int display_mhz = 0;
  int pulses = 0;
  int painted = 0;
  gint64 last_report = 0;
};

Clock* clock_for(FlEngine* engine) {
  return static_cast<Clock*>(g_object_get_data(G_OBJECT(engine), "phone-clock"));
}

void measure(Clock* clock) {
  if (!clock->window) return;
  GdkDisplay* display = gtk_widget_get_display(clock->window);
  GdkWindow* window = gtk_widget_get_window(clock->window);
  auto* monitor = window ? gdk_display_get_monitor_at_window(display, window)
                         : gdk_display_get_primary_monitor(display);
  if (!monitor && gdk_display_get_n_monitors(display) > 0)
    monitor = gdk_display_get_monitor(display, 0);
  const int mhz = monitor ? gdk_monitor_get_refresh_rate(monitor) : 0;
  const int active_rate = mhz > 0 ? mhz : 60000;
  clock->display_mhz = mhz;
  const bool idle = clock->automatic && !clock->motion && !clock->full;
  const int rate = idle ? std::min(active_rate, 60000) : active_rate;
  clock->period = 1000000000000LL / rate;
}

struct Ticket {
  GWeakRef engine;
  intptr_t baton;
  uint64_t scheduled;
  explicit Ticket(FlEngine* owner) { g_weak_ref_init(&engine, owner); }
  ~Ticket() { g_weak_ref_clear(&engine); }
};

gboolean deliver(gpointer data) {
  auto* t = static_cast<Ticket*>(data);
  g_autoptr(FlEngine) e = static_cast<FlEngine*>(g_weak_ref_get(&t->engine));
  if (!e || !e->engine) return G_SOURCE_REMOVE;
  auto* clock = clock_for(e);
  const uint64_t now = e->embedder_api.GetCurrentTime();
  const uint64_t period = clock->period.load();
  const uint64_t missed = now > t->scheduled ? (now - t->scheduled) / period : 0;
  const uint64_t start = std::min(now, t->scheduled + missed * period);
  clock->previous = start;
  if (clock->report) {
    clock->pulses++;
    const gint64 time = g_get_monotonic_time();
    if (time - clock->last_report >= 1000000) {
      g_print("DSH_TIMING us=%ld mhz=%ld pulses=%d paints=%d\n",
              long(time - clock->last_report), long(1000000000000LL / period),
              clock->pulses, clock->painted);
      clock->pulses = clock->painted = 0;
      clock->last_report = time;
    }
  }
  e->embedder_api.OnVsync(e->engine, t->baton, start, start + period);
  return G_SOURCE_REMOVE;
}

// A request can come from the Dart thread. Only the platform context touches
// GTK, owns the clock and calls OnVsync. Absolute deadlines avoid ms rounding.
gboolean schedule(gpointer data) {
  auto* request = static_cast<Ticket*>(data);
  g_autoptr(FlEngine) e = static_cast<FlEngine*>(g_weak_ref_get(&request->engine));
  if (!e) return G_SOURCE_REMOVE;
  auto* clock = clock_for(e);
  const gint64 us = g_get_monotonic_time();
  const gint64 now = e->embedder_api.GetCurrentTime();
  const gint64 period = clock->period.load();
  auto* ticket = new Ticket(e);
  ticket->baton = request->baton;
  gint64 next = clock->previous + period;
  if (!clock->previous || next + period <= now) next = now;
  ticket->scheduled = next;
  GSource* source = g_timeout_source_new(1000);
  g_source_set_priority(source, G_PRIORITY_HIGH_IDLE - 10);
  g_source_set_ready_time(source, us + std::max<gint64>(0, (next - now + 999) / 1000));
  g_source_set_callback(source, deliver, ticket, [](gpointer p) { delete static_cast<Ticket*>(p); });
  g_source_attach(source, nullptr);
  g_source_unref(source);
  return G_SOURCE_REMOVE;
}

void request_vsync(void* data, intptr_t baton) {
  auto* request = new Ticket(static_cast<FlEngine*>(data));
  request->baton = baton;
  g_main_context_invoke_full(nullptr, G_PRIORITY_DEFAULT, schedule, request,
                             [](gpointer p) { delete static_cast<Ticket*>(p); });
}

FlutterEngineResult init(size_t version, const FlutterRendererConfig* config,
                         const FlutterProjectArgs* project, void* user_data,
                         FlutterEngine* engine) {
  auto* e = static_cast<FlEngine*>(user_data);
  auto* c = clock_for(e);
  e->embedder_api.Initialize = c->initialize;
  FlutterProjectArgs args = *project;
  if (!args.vsync_callback) args.vsync_callback = request_vsync;
  return c->initialize(version, config, &args, user_data, engine);
}

void handle(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* c = static_cast<Clock*>(data);
  FlValue* args = fl_method_call_get_args(call);
  if (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* mode = fl_value_lookup_string(args, "mode");
    FlValue* active = fl_value_lookup_string(args, "active");
    if (mode && fl_value_get_type(mode) == FL_VALUE_TYPE_STRING) {
      c->full = !strcmp(fl_value_get_string(mode), "max");
      c->automatic = !strcmp(fl_value_get_string(mode), "auto");
    }
    if (active && fl_value_get_type(active) == FL_VALUE_TYPE_BOOL)
      c->motion = fl_value_get_bool(active);
  }
  measure(c);
  g_autoptr(FlValue) mhz = fl_value_new_int(c->display_mhz);
  fl_method_call_respond_success(call, mhz, nullptr);
}
}  // namespace

void phone_clock_install(FlView* view, GtkWindow* window) {
  FlEngine* engine = fl_view_get_engine(view);
  GTypeQuery query{};
  g_type_query(fl_engine_get_type(), &query);
  if (query.instance_size != sizeof(FlEngine) ||
      engine->embedder_api.struct_size != sizeof(FlutterEngineProcTable) ||
      !engine->embedder_api.Initialize || !engine->embedder_api.OnVsync) {
    g_warning("Unexpected GTK embedder ABI, retaining the SDK scheduler");
    return;
  }
  auto* c = new Clock();
  c->window = GTK_WIDGET(window);
  g_object_add_weak_pointer(G_OBJECT(window), reinterpret_cast<gpointer*>(&c->window));
  c->report = g_getenv("DSH_GO_FRAME_REPORT") != nullptr;
  c->last_report = g_get_monotonic_time();
  c->initialize = engine->embedder_api.Initialize;
  g_object_set_data_full(G_OBJECT(engine), "phone-clock", c, [](gpointer p) {
    auto* c = static_cast<Clock*>(p);
    if (c->window)
      g_object_remove_weak_pointer(G_OBJECT(c->window), reinterpret_cast<gpointer*>(&c->window));
    delete c;
  });
  engine->embedder_api.Initialize = init;
  measure(c);
  g_signal_connect_object(window, "map", G_CALLBACK(+[](GtkWidget*, FlEngine* e) {
    measure(clock_for(e));
  }), engine, G_CONNECT_DEFAULT);
  if (c->report)
    g_signal_connect_object(window, "draw", G_CALLBACK(+[](GtkWidget*, cairo_t*, FlEngine* e) -> gboolean {
      clock_for(e)->painted++;
      return FALSE;
    }), engine, G_CONNECT_DEFAULT);
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "dsh/linux-refresh", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handle, c, nullptr);
}
