#include "speaker_mute.h"

#include <windows.h>
#include <endpointvolume.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>

#include <string>

using Microsoft::WRL::ComPtr;

namespace speaker_mute {
namespace {

bool g_we_muted = false;   // SpanCast changed the mute state
BOOL g_previous = FALSE;   // the user's own state before that
std::wstring g_device_id;  // device we muted (restore that one)

ComPtr<IAudioEndpointVolume> EndpointVolume(const std::wstring& id) {
  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&enumerator)))) {
    return nullptr;
  }
  ComPtr<IMMDevice> device;
  HRESULT hr = id.empty() ? enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device)
                          : enumerator->GetDevice(id.c_str(), &device);
  if (FAILED(hr) || !device) return nullptr;
  ComPtr<IAudioEndpointVolume> volume;
  device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr,
                   reinterpret_cast<void**>(volume.GetAddressOf()));
  return volume;
}

std::wstring MarkerPath() {
  wchar_t dir[MAX_PATH];
  DWORD n = GetTempPathW(MAX_PATH, dir);
  return std::wstring(dir, n) + L"spancast_speakers_muted";
}

std::wstring DefaultDeviceId() {
  ComPtr<IMMDeviceEnumerator> enumerator;
  if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                              IID_PPV_ARGS(&enumerator)))) {
    return L"";
  }
  ComPtr<IMMDevice> device;
  if (FAILED(enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device))) return L"";
  LPWSTR raw = nullptr;
  if (FAILED(device->GetId(&raw)) || !raw) return L"";
  std::wstring id(raw);
  CoTaskMemFree(raw);
  return id;
}

}  // namespace

bool SetMuted(bool mute) {
  HRESULT co = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  bool ok = false;
  if (mute) {
    if (!g_we_muted) {
      g_device_id = DefaultDeviceId();
      auto volume = EndpointVolume(g_device_id);
      if (volume && SUCCEEDED(volume->GetMute(&g_previous)) &&
          SUCCEEDED(volume->SetMute(TRUE, nullptr))) {
        g_we_muted = true;
        // Crash safety: if SpanCast dies while muted, the next start unmutes.
        if (!g_previous) {
          HANDLE f = CreateFileW(MarkerPath().c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                                 FILE_ATTRIBUTE_NORMAL, nullptr);
          if (f != INVALID_HANDLE_VALUE) CloseHandle(f);
        }
        ok = true;
      }
    } else {
      ok = true;
    }
  } else {
    Restore();
    ok = true;
  }
  if (SUCCEEDED(co)) CoUninitialize();
  return ok;
}

void Restore() {
  if (!g_we_muted) return;
  HRESULT co = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (auto volume = EndpointVolume(g_device_id)) {
    volume->SetMute(g_previous, nullptr);
  }
  g_we_muted = false;
  g_device_id.clear();
  DeleteFileW(MarkerPath().c_str());
  if (SUCCEEDED(co)) CoUninitialize();
}

void RecoverAfterCrash() {
  if (GetFileAttributesW(MarkerPath().c_str()) == INVALID_FILE_ATTRIBUTES) return;
  HRESULT co = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (auto volume = EndpointVolume(L"")) volume->SetMute(FALSE, nullptr);
  DeleteFileW(MarkerPath().c_str());
  if (SUCCEEDED(co)) CoUninitialize();
}

}  // namespace speaker_mute
