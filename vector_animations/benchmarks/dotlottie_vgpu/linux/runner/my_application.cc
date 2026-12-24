#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <sys/resource.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fstream>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

struct ProcessCpuSnapshot {
  int64_t user_us;
  int64_t sys_us;
  uint64_t wall_ns;
};

struct ProcessMemSnapshot {
  uint64_t rss_bytes;
  uint64_t rss_peak_bytes;
};

uint64_t g_launch_start_ns = 0;

uint64_t monotonic_now_ns() {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
    return 0;
  }
  return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
         static_cast<uint64_t>(ts.tv_nsec);
}

ProcessCpuSnapshot capture_cpu() {
  struct rusage ru;
  std::memset(&ru, 0, sizeof(ru));
  getrusage(RUSAGE_SELF, &ru);
  int64_t user_us = static_cast<int64_t>(ru.ru_utime.tv_sec) * 1000000LL +
                    static_cast<int64_t>(ru.ru_utime.tv_usec);
  int64_t sys_us = static_cast<int64_t>(ru.ru_stime.tv_sec) * 1000000LL +
                   static_cast<int64_t>(ru.ru_stime.tv_usec);
  return ProcessCpuSnapshot{user_us, sys_us, monotonic_now_ns()};
}

uint64_t parse_proc_status_kb(const std::string& line, const char* prefix) {
  const size_t prefix_len = std::strlen(prefix);
  if (line.compare(0, prefix_len, prefix) != 0) {
    return 0;
  }
  const char* p = line.c_str() + prefix_len;
  char* end = nullptr;
  unsigned long long kb = std::strtoull(p, &end, 10);
  return (end != p) ? static_cast<uint64_t>(kb) * 1024ULL : 0ULL;
}

ProcessMemSnapshot capture_mem() {
  ProcessMemSnapshot snap{0, 0};
  std::ifstream in("/proc/self/status");
  std::string line;
  while (std::getline(in, line)) {
    if (snap.rss_bytes == 0) {
      snap.rss_bytes = parse_proc_status_kb(line, "VmRSS:");
    }
    if (snap.rss_peak_bytes == 0) {
      snap.rss_peak_bytes = parse_proc_status_kb(line, "VmHWM:");
    }
  }
  return snap;
}

void emit_stdout(const char* line) {
  std::fputs(line, stdout);
  std::fputc('\n', stdout);
  std::fflush(stdout);
}

const gchar* lookup_string_arg(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) {
    return nullptr;
  }
  FlValue* val = fl_value_lookup_string(args, key);
  if (val == nullptr || fl_value_get_type(val) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  return fl_value_get_string(val);
}

gboolean exit_timeout_cb(gpointer user_data) {
  (void)user_data;
  // Flush all telemetry and terminate directly. Calling g_application_quit()
  // on GTK3 leaves GtkApplicationWindow alive via its app reference cycle
  // (GNOME/gtk#6190), causing exit() static destructors to race with
  // Flutter/Impeller/Mesa threads and crash with SIGSEGV (-11).
  std::fflush(stdout);
  std::fflush(stderr);
  _exit(0);
}

}  // namespace

void a2a_record_launch_start() { g_launch_start_ns = monotonic_now_ns(); }

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* trace_channel;
  gboolean has_steady_start;
  ProcessCpuSnapshot steady_start_cpu;
  ProcessMemSnapshot steady_start_mem;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void trace_method_call_cb(FlMethodChannel* channel,
                                 FlMethodCall* method_call,
                                 gpointer user_data) {
  (void)channel;
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (std::strcmp(method, "beginAsync") == 0) {
    const gchar* name = lookup_string_arg(args, "name");
    if (name != nullptr && std::strcmp(name, "a2a_steady_state") == 0) {
      self->steady_start_cpu = capture_cpu();
      self->steady_start_mem = capture_mem();
      self->has_steady_start = TRUE;
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (std::strcmp(method, "endAsync") == 0) {
    const gchar* name = lookup_string_arg(args, "name");
    if (name != nullptr && std::strcmp(name, "a2a_steady_state") == 0 &&
        self->has_steady_start) {
      self->has_steady_start = FALSE;
      ProcessCpuSnapshot end_cpu = capture_cpu();
      ProcessMemSnapshot end_mem = capture_mem();
      double wall_ms =
          static_cast<double>(end_cpu.wall_ns - self->steady_start_cpu.wall_ns) /
          1000000.0;
      double user_ms =
          static_cast<double>(end_cpu.user_us - self->steady_start_cpu.user_us) /
          1000.0;
      double sys_ms =
          static_cast<double>(end_cpu.sys_us - self->steady_start_cpu.sys_us) /
          1000.0;
      double total_cpu_ms = user_ms + sys_ms;
      double cpu_pct_1core =
          wall_ms > 0.0 ? (100.0 * total_cpu_ms / wall_ms) : 0.0;
      double rss_start_mb =
          static_cast<double>(self->steady_start_mem.rss_bytes) / 1048576.0;
      double rss_mb =
          static_cast<double>(end_mem.rss_bytes) / 1048576.0;
      double rss_peak_mb =
          static_cast<double>(end_mem.rss_peak_bytes) / 1048576.0;
      char buf[512];
      std::snprintf(
          buf, sizeof(buf),
          "A2A_LINUX_METRICS {\"wallMs\":%.1f,\"userCpuMs\":%.3f,"
          "\"sysCpuMs\":%.3f,\"totalCpuMs\":%.3f,\"cpuPct1Core\":%.2f,"
          "\"rssStartMb\":%.2f,\"rssMb\":%.2f,\"rssPeakMb\":%.2f}",
          wall_ms, user_ms, sys_ms, total_cpu_ms, cpu_pct_1core,
          rss_start_mb, rss_mb, rss_peak_mb);
      emit_stdout(buf);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (std::strcmp(method, "markFullyDrawn") == 0 ||
      std::strcmp(method, "getElapsedMs") == 0) {
    double elapsed_ms =
        static_cast<double>(monotonic_now_ns() - g_launch_start_ns) / 1000000.0;
    g_autoptr(FlValue) val = fl_value_new_float(elapsed_ms);
    fl_method_call_respond_success(method_call, val, nullptr);
    return;
  }

  if (std::strcmp(method, "logLine") == 0) {
    const gchar* line = lookup_string_arg(args, "line");
    if (line != nullptr) {
      emit_stdout(line);
    }
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    return;
  }

  if (std::strcmp(method, "notifyDone") == 0) {
    fl_method_call_respond_success(method_call, nullptr, nullptr);
    const char* auto_exit = std::getenv("A2A_AUTO_EXIT");
    if (auto_exit != nullptr && std::strcmp(auto_exit, "1") == 0) {
      g_timeout_add(150, exit_timeout_cb, self);
    }
    return;
  }

  fl_method_call_respond_not_implemented(method_call, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  (void)self;
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  // Fixed deterministic 720x960 portrait window for 2x3 animation grid.
  gtk_window_set_default_size(window, 720, 960);
  gtk_window_set_title(window, "bench_dotlottie_vgpu");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);
  fl_dart_project_set_enable_flutter_gpu(project, TRUE);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  FlBinaryMessenger* messenger =
      fl_engine_get_binary_messenger(fl_view_get_engine(view));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->trace_channel = fl_method_channel_new(
      messenger, "a2a/trace", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->trace_channel, trace_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  if (self->trace_channel != nullptr) {
    fl_method_channel_set_method_call_handler(
        self->trace_channel, nullptr, nullptr, nullptr);
  }
  g_clear_object(&self->trace_channel);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  (void)self;
}

MyApplication* my_application_new() {
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
