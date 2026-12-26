// Local media playback for the existing Flutter texture contract.
#include <flutter_linux/flutter_linux.h>
#include <gst/app/gstappsink.h>
#include <gst/video/video.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <memory>
#include <vector>

namespace {
struct PhotoTexture {
  FlPixelBufferTexture parent;
  uint8_t* pixels;
  guint width;
  guint height;
  GMutex lock;
  GstSample* pending;
};
using PhotoTextureClass = FlPixelBufferTextureClass;
G_DEFINE_TYPE(PhotoTexture, photo_texture, fl_pixel_buffer_texture_get_type())

gboolean copy_pixels(FlPixelBufferTexture* texture, const uint8_t** buffer,
                     uint32_t* width, uint32_t* height, GError**) {
  auto* t = reinterpret_cast<PhotoTexture*>(texture);
  g_mutex_lock(&t->lock);
  auto* sample = t->pending;
  t->pending = nullptr;
  g_mutex_unlock(&t->lock);
  if (sample) {
    GstVideoInfo info;
    GstVideoFrame frame;
    if (gst_video_info_from_caps(&info, gst_sample_get_caps(sample)) &&
        info.width == static_cast<int>(t->width) && info.height == static_cast<int>(t->height) &&
        gst_video_frame_map(&frame, &info, gst_sample_get_buffer(sample), GST_MAP_READ)) {
      auto* bytes = static_cast<uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&frame, 0));
      for (guint i = 0; i < t->height; ++i)
        memcpy(t->pixels + i * t->width * 4, bytes + i * GST_VIDEO_FRAME_PLANE_STRIDE(&frame, 0), t->width * 4);
      gst_video_frame_unmap(&frame);
    }
    gst_sample_unref(sample);
  }
  *width = t->width;
  *height = t->height;
  *buffer = t->pixels;
  return t->pixels != nullptr;
}

void photo_texture_init(PhotoTexture* t) { g_mutex_init(&t->lock); }
void photo_texture_class_init(PhotoTextureClass* cls) {
  cls->copy_pixels = copy_pixels;
  G_OBJECT_CLASS(cls)->finalize = [](GObject* object) {
    auto* t = reinterpret_cast<PhotoTexture*>(object);
    if (t->pending) gst_sample_unref(t->pending);
    g_mutex_clear(&t->lock);
    g_free(t->pixels);
    G_OBJECT_CLASS(photo_texture_parent_class)->finalize(object);
  };
}

struct Playback {
  FlTextureRegistrar* registrar = nullptr;
  PhotoTexture* texture = nullptr;
  GstElement* playbin = nullptr;
  GstElement* sink = nullptr;
  bool registered = false;
  bool playing = false;
  double rate = 1.0;
  gint64 duration = 0;

  ~Playback() {
    if (playbin) gst_element_set_state(playbin, GST_STATE_NULL);
    if (registered) fl_texture_registrar_unregister_texture(registrar, FL_TEXTURE(texture));
    if (playbin) gst_object_unref(playbin);
    if (sink) gst_object_unref(sink);
    if (texture) g_object_unref(texture);
  }

  GstFlowReturn submit(GstSample* sample) {
    if (!sample) return GST_FLOW_EOS;
    g_mutex_lock(&texture->lock);
    if (texture->pending) gst_sample_unref(texture->pending);
    texture->pending = sample;
    g_mutex_unlock(&texture->lock);
    fl_texture_registrar_mark_texture_frame_available(registrar, FL_TEXTURE(texture));
    return GST_FLOW_OK;
  }

  bool open(const char* path, bool audio) {
    if (!g_path_is_absolute(path) || !g_file_test(path, G_FILE_TEST_IS_REGULAR)) return false;
    g_autofree gchar* uri = gst_filename_to_uri(path, nullptr);
    if (!uri) return false;
    playbin = gst_element_factory_make("playbin", nullptr);
    if (!playbin) return false;
    gst_object_ref_sink(playbin);
    sink = gst_element_factory_make(audio ? "fakesink" : "appsink", nullptr);
    if (!sink) return false;
    gst_object_ref_sink(sink);
    if (!audio) {
      auto* caps = gst_caps_from_string("video/x-raw,format=RGBA,pixel-aspect-ratio=1/1");
      g_object_set(sink, "caps", caps, "max-buffers", 2u, "drop", TRUE, nullptr);
      gst_caps_unref(caps);
    }
    g_object_set(playbin, "uri", uri, "video-sink", sink, nullptr);
    if (gst_element_set_state(playbin, GST_STATE_PAUSED) == GST_STATE_CHANGE_FAILURE ||
        gst_element_get_state(playbin, nullptr, nullptr, 4 * GST_SECOND) != GST_STATE_CHANGE_SUCCESS)
      return false;
    gst_element_query_duration(playbin, GST_FORMAT_TIME, &duration);
    guint width = 0, height = 0;
    GstSample* first = nullptr;
    if (!audio) {
      first = gst_app_sink_try_pull_preroll(GST_APP_SINK(sink), GST_SECOND);
      GstVideoInfo info;
      if (!first || !gst_video_info_from_caps(&info, gst_sample_get_caps(first))) {
        if (first) gst_sample_unref(first);
        return false;
      }
      width = info.width;
      height = info.height;
    }
    texture = static_cast<PhotoTexture*>(g_object_new(photo_texture_get_type(), nullptr));
    texture->width = width;
    texture->height = height;
    if (!audio) texture->pixels = static_cast<uint8_t*>(g_try_malloc0_n(width * 4, height));
    if ((!audio && !texture->pixels) ||
        !fl_texture_registrar_register_texture(registrar, FL_TEXTURE(texture))) {
      if (first) gst_sample_unref(first);
      return false;
    }
    registered = true;
    if (first) {
      submit(first);
      GstAppSinkCallbacks callbacks{};
      callbacks.new_sample = [](GstAppSink* s, gpointer data) {
        return static_cast<Playback*>(data)->submit(gst_app_sink_pull_sample(s));
      };
      callbacks.new_preroll = [](GstAppSink* s, gpointer data) {
        return static_cast<Playback*>(data)->submit(gst_app_sink_pull_preroll(s));
      };
      gst_app_sink_set_callbacks(GST_APP_SINK(sink), &callbacks, this, nullptr);
    }
    return true;
  }

  gint64 position() {
    gint64 pos = 0;
    gst_element_query_position(playbin, GST_FORMAT_TIME, &pos);
    return std::max<gint64>(0, pos);
  }

  bool seek(gint64 to, double speed) {
    if (!std::isfinite(speed) || speed <= 0 || to < 0) return false;
    if (!gst_element_seek(playbin, speed, GST_FORMAT_TIME,
            static_cast<GstSeekFlags>(GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE),
            GST_SEEK_TYPE_SET, to, GST_SEEK_TYPE_NONE, GST_CLOCK_TIME_NONE)) return false;
    rate = speed;
    return true;
  }
};

struct Players {
  FlTextureRegistrar* registrar;
  std::map<int64_t, std::unique_ptr<Playback>> items;
};

void error(FlMethodCall* call, const char* code) {
  fl_method_call_respond_error(call, code, "Local media playback failed", nullptr, nullptr);
}
void handle_video(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  auto* players = static_cast<Players*>(data);
  FlValue* args = fl_method_call_get_args(call);
  if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return error(call, "invalid_args");
  auto lookup = [args](const char* key) { return fl_value_lookup_string(args, key); };
  const char* method = fl_method_call_get_name(call);
  g_autoptr(FlValue) result = fl_value_new_map();
  auto put = [result](const char* key, gint64 number) {
    fl_value_set_string_take(result, key, fl_value_new_int(number));
  };
  if (!strcmp(method, "open")) {
    auto* path = lookup("path");
    auto* audio = lookup("audio");
    if (!path || fl_value_get_type(path) != FL_VALUE_TYPE_STRING) return error(call, "invalid_args");
    auto item = std::make_unique<Playback>();
    item->registrar = players->registrar;
    if (!item->open(fl_value_get_string(path), audio && fl_value_get_bool(audio))) return error(call, "unsupported");
    gint64 id = fl_texture_get_id(FL_TEXTURE(item->texture));
    put("texture", id);
    put("width", item->texture->width);
    put("height", item->texture->height);
    put("durationMs", item->duration / GST_MSECOND);
    players->items.emplace(id, std::move(item));
    fl_method_call_respond_success(call, result, nullptr);
    return;
  }
  auto* id = lookup("texture");
  if (!id || fl_value_get_type(id) != FL_VALUE_TYPE_INT) return error(call, "invalid_args");
  auto found = players->items.find(fl_value_get_int(id));
  if (found == players->items.end()) return error(call, "closed");
  auto& item = *found->second;
  if (!strcmp(method, "state")) {
    GstBus* bus = gst_element_get_bus(item.playbin);
    GstMessage* message = gst_bus_pop_filtered(bus, static_cast<GstMessageType>(GST_MESSAGE_ERROR | GST_MESSAGE_EOS));
    gst_object_unref(bus);
    if (message) {
      item.playing = false;
      bool failed = GST_MESSAGE_TYPE(message) == GST_MESSAGE_ERROR;
      gst_message_unref(message);
      if (failed) return error(call, "failed");
    }
    put("positionMs", item.position() / GST_MSECOND);
    put("durationMs", item.duration / GST_MSECOND);
    fl_value_set_string_take(result, "playing", fl_value_new_bool(item.playing));
    fl_method_call_respond_success(call, result, nullptr);
    return;
  }
  if (!strcmp(method, "close")) {
    players->items.erase(found);
  } else if (!strcmp(method, "play") || !strcmp(method, "pause")) {
    bool playing = !strcmp(method, "play");
    if (playing && item.duration > 0 && item.position() >= item.duration - GST_MSECOND) item.seek(0, item.rate);
    if (gst_element_set_state(item.playbin, playing ? GST_STATE_PLAYING : GST_STATE_PAUSED) == GST_STATE_CHANGE_FAILURE)
      return error(call, "failed");
    item.playing = playing;
  } else if (!strcmp(method, "seek")) {
    auto* position = lookup("positionMs");
    if (!position || !item.seek(fl_value_get_int(position) * GST_MSECOND, item.rate)) return error(call, "seek");
  } else if (!strcmp(method, "speed")) {
    auto* speed = lookup("speed");
    if (!speed || !item.seek(item.position(), fl_value_get_float(speed))) return error(call, "speed");
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}
}  // namespace

void phone_video_install(FlView* view) {
  if (!gst_init_check(nullptr, nullptr, nullptr)) return;
  FlEngine* engine = fl_view_get_engine(view);
  auto* players = new Players{fl_engine_get_texture_registrar(engine), {}};
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(engine), "dsh/phone-video", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handle_video, players,
      [](gpointer data) { delete static_cast<Players*>(data); });
}
