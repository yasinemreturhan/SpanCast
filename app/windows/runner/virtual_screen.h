#ifndef RUNNER_VIRTUAL_SCREEN_H_
#define RUNNER_VIRTUAL_SCREEN_H_

#include <string>

// "2. Ekran Yap": a virtual monitor (Virtual Display Driver) that SpanCast
// adds to the desktop while sharing and removes again afterwards. Attaching
// and detaching use the normal display settings API (no admin rights); only
// the one-time driver install needs elevation.
namespace virtual_screen {

struct Status {
  bool installed = false;  // driver present (a "Virtual Display Driver" display exists)
  bool attached = false;   // currently part of the desktop
  std::string id;          // capture source id (EnumDisplayDevices index)
};

Status GetStatus();

// Extends the desktop with the virtual monitor (to the right). Returns its
// capture source id, or "" on failure.
std::string Attach(int width, int height);

// Removes the virtual monitor from the desktop again.
bool Detach();

// Detaches if a previous run crashed while the virtual monitor was attached.
void RecoverAfterCrash();

}  // namespace virtual_screen

#endif  // RUNNER_VIRTUAL_SCREEN_H_
