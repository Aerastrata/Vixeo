#include "my_application.h"

#include <gtk/gtk.h>

int main(int argc, char** argv) {
  // Prefer the native Wayland backend, falling back to X11 automatically when
  // Wayland isn't available. Without this, GTK defaults to X11 and the app runs
  // through XWayland, which on a HiDPI/4K display renders into a downscaled
  // buffer that the compositor then upscales — softening and adding grain to
  // the whole surface, images and composited video alike. Must run before GTK
  // opens the display.
  gdk_set_allowed_backends("wayland,x11");

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
