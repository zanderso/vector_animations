#include "my_application.h"

int main(int argc, char** argv) {
  a2a_record_launch_start();
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
