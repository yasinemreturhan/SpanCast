#include "virtual_screen.h"

#include <windows.h>

#include <cwchar>
#include <string>

namespace virtual_screen {
namespace {

struct Found {
  bool ok = false;
  DWORD index = 0;
  std::wstring device;  // e.g. \\.\DISPLAY3
  bool attached = false;
};

Found FindVirtualDisplay() {
  Found result;
  DISPLAY_DEVICEW dd;
  dd.cb = sizeof(dd);
  for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &dd, 0); ++i) {
    if (wcsstr(dd.DeviceString, L"Virtual Display Driver") != nullptr) {
      result.ok = true;
      result.index = i;
      result.device = dd.DeviceName;
      result.attached = (dd.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) != 0;
      return result;
    }
    dd.cb = sizeof(dd);
  }
  return result;
}

std::wstring MarkerPath() {
  wchar_t dir[MAX_PATH];
  DWORD n = GetTempPathW(MAX_PATH, dir);
  return std::wstring(dir, n) + L"spancast_virtual_screen_on";
}

bool Apply(const std::wstring& device, DEVMODEW* mode) {
  LONG r = ChangeDisplaySettingsExW(device.c_str(), mode, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr);
  if (r != DISP_CHANGE_SUCCESSFUL) return false;
  return ChangeDisplaySettingsExW(nullptr, nullptr, nullptr, 0, nullptr) == DISP_CHANGE_SUCCESSFUL;
}

}  // namespace

Status GetStatus() {
  Status s;
  Found f = FindVirtualDisplay();
  s.installed = f.ok;
  s.attached = f.attached;
  if (f.ok) s.id = std::to_string(f.index);
  return s;
}

std::string Attach(int width, int height) {
  Found f = FindVirtualDisplay();
  if (!f.ok) return "";
  if (!f.attached) {
    DEVMODEW mode = {};
    mode.dmSize = sizeof(mode);
    mode.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT;
    // Place it to the right of everything that is on the desktop now.
    mode.dmPosition.x = GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN);
    mode.dmPosition.y = 0;
    mode.dmPelsWidth = width;
    mode.dmPelsHeight = height;
    if (!Apply(f.device, &mode)) return "";
  }
  HANDLE marker = CreateFileW(MarkerPath().c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, nullptr);
  if (marker != INVALID_HANDLE_VALUE) CloseHandle(marker);
  return std::to_string(f.index);
}

bool Detach() {
  DeleteFileW(MarkerPath().c_str());
  Found f = FindVirtualDisplay();
  if (!f.ok || !f.attached) return true;
  DEVMODEW mode = {};
  mode.dmSize = sizeof(mode);
  // A zero-sized mode at 0,0 removes the display from the desktop.
  mode.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT;
  return Apply(f.device, &mode);
}

void RecoverAfterCrash() {
  if (GetFileAttributesW(MarkerPath().c_str()) != INVALID_FILE_ATTRIBUTES) Detach();
}

}  // namespace virtual_screen
