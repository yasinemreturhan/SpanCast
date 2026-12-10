#include "flutter_window.h"

#include <optional>
#include <string>

#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "speaker_mute.h"
#include "virtual_screen.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  speaker_mute::RecoverAfterCrash();
  virtual_screen::RecoverAfterCrash();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // Monitor list for the share screen. The ids are the raw EnumDisplayDevices
  // indexes of active displays, which is what libwebrtc uses as screen source
  // ids, so Dart can match them with desktopCapturer sources.
  display_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "app.spancast/display",
      &flutter::StandardMethodCodec::GetInstance());
  display_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "virtualScreenStatus") {
          auto s = virtual_screen::GetStatus();
          flutter::EncodableMap m;
          m[flutter::EncodableValue("installed")] = flutter::EncodableValue(s.installed);
          m[flutter::EncodableValue("attached")] = flutter::EncodableValue(s.attached);
          m[flutter::EncodableValue("id")] = flutter::EncodableValue(s.id);
          result->Success(flutter::EncodableValue(m));
          return;
        }
        if (call.method_name() == "attachVirtualScreen") {
          int width = 1920, height = 1080;
          if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto w = args->find(flutter::EncodableValue("width"));
            auto h = args->find(flutter::EncodableValue("height"));
            if (w != args->end() && std::holds_alternative<int>(w->second)) width = std::get<int>(w->second);
            if (h != args->end() && std::holds_alternative<int>(h->second)) height = std::get<int>(h->second);
          }
          result->Success(flutter::EncodableValue(virtual_screen::Attach(width, height)));
          return;
        }
        if (call.method_name() == "detachVirtualScreen") {
          result->Success(flutter::EncodableValue(virtual_screen::Detach()));
          return;
        }
        if (call.method_name() == "setSpeakersMuted") {
          const auto* muted = std::get_if<bool>(call.arguments());
          result->Success(flutter::EncodableValue(speaker_mute::SetMuted(muted && *muted)));
          return;
        }
        if (call.method_name() != "screens") {
          result->NotImplemented();
          return;
        }
        flutter::EncodableList list;
        DISPLAY_DEVICEW device;
        device.cb = sizeof(device);
        for (DWORD index = 0; EnumDisplayDevicesW(nullptr, index, &device, 0); ++index) {
          if (device.StateFlags & DISPLAY_DEVICE_ACTIVE) {
            flutter::EncodableMap item;
            item[flutter::EncodableValue("id")] = flutter::EncodableValue(std::to_string(index));
            item[flutter::EncodableValue("primary")] =
                flutter::EncodableValue((device.StateFlags & DISPLAY_DEVICE_PRIMARY_DEVICE) != 0);
            list.push_back(flutter::EncodableValue(item));
          }
          device.cb = sizeof(device);
        }
        result->Success(flutter::EncodableValue(list));
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  display_channel_ = nullptr;
  speaker_mute::Restore();  // never leave the PC muted
  virtual_screen::RecoverAfterCrash();  // and never leave the virtual screen on
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
