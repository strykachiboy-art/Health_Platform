#include "flutter_window.h"

#include <optional>
#include <dwmapi.h>
#include <mmsystem.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  // Entire application window is protected. Query the actual current affinity,
  // not merely the return value of a previous SetWindowDisplayAffinity call.
  constexpr DWORD kExcludeFromCapture = 0x00000011;
  SetWindowDisplayAffinity(GetHandle(), kExcludeFromCapture);

  #ifndef DWMWA_DISALLOW_PEEK
  #define DWMWA_DISALLOW_PEEK 11
  #endif
  #ifndef DWMWA_EXCLUDED_FROM_PEEK
  #define DWMWA_EXCLUDED_FROM_PEEK 12
  #endif

  BOOL disallow_peek = TRUE;
  DwmSetWindowAttribute(GetHandle(), DWMWA_DISALLOW_PEEK, &disallow_peek, sizeof(disallow_peek));
  DwmSetWindowAttribute(GetHandle(), DWMWA_EXCLUDED_FROM_PEEK, &disallow_peek, sizeof(disallow_peek));
  protection_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(),
      "clinic_system_pro/protected_media", &flutter::StandardMethodCodec::GetInstance());
  protection_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        DWORD affinity = 0;
        const bool protected_window = GetHandle() && GetWindowDisplayAffinity(GetHandle(), &affinity)
                                      && affinity == 0x00000011;
        if (call.method_name() == "isProtected") {
          result->Success(flutter::EncodableValue(protected_window)); return;
        }
        if (call.method_name() == "stopWav") {
          StopVoiceNote(); result->Success(flutter::EncodableValue(true)); return;
        }
        if (call.method_name() != "playWav") { result->NotImplemented(); return; }
        StopVoiceNote();
        const auto* args = call.arguments();
        const auto* bytes = args ? std::get_if<std::vector<uint8_t>>(args) : nullptr;
        // RIFF/WAVE PCM envelope. The upload backend already validates WAV;
        // this local boundary accepts only our bounded canonical recording form.
        auto u32 = [](const uint8_t* b) -> uint32_t {
          return uint32_t(b[0]) | (uint32_t(b[1]) << 8) |
                 (uint32_t(b[2]) << 16) | (uint32_t(b[3]) << 24);
        };
        const uint32_t size32 = static_cast<uint32_t>(bytes->size());
        if (!protected_window || !bytes || size32 < 44U || size32 > (5U * 1024U * 1024U + 44U) ||
            std::memcmp(bytes->data(), "RIFF", 4) != 0 ||
            std::memcmp(bytes->data()+8, "WAVEfmt ", 8) != 0 ||
            u32(bytes->data()+4) != (size32 - 8U) || u32(bytes->data()+16) != 16U ||
            (u32(bytes->data()+20) != 0x00010001U && u32(bytes->data()+20) != 0x00020001U) ||
            u32(bytes->data()+24) < 8000U || u32(bytes->data()+24) > 48000U ||
            u32(bytes->data()+32) != (u32(bytes->data()+20) == 0x00010001U ? 0x00100002U : 0x00100004U) ||
            u32(bytes->data()+28) != u32(bytes->data()+24) * (u32(bytes->data()+20) == 0x00010001U ? 2U : 4U) ||
            std::memcmp(bytes->data()+36, "data", 4) != 0 ||
            u32(bytes->data()+40) != (size32 - 44U) || (size32 - 44U) % 2U != 0U) {
          result->Success(flutter::EncodableValue(false)); return;
        }
        voice_bytes_ = *bytes;
        const bool played = PlaySoundW(reinterpret_cast<LPCWSTR>(voice_bytes_.data()), nullptr,
                                      SND_MEMORY | SND_ASYNC | SND_NODEFAULT) != FALSE;
        if (!played) StopVoiceNote();
        result->Success(flutter::EncodableValue(played));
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

void FlutterWindow::StopVoiceNote() {
  if (!voice_bytes_.empty()) {
    PlaySoundW(nullptr, nullptr, 0);
    SecureZeroMemory(voice_bytes_.data(), voice_bytes_.size());
    voice_bytes_.clear();
  }
}

void FlutterWindow::OnDestroy() {
  StopVoiceNote();
  if (protection_channel_) {
    protection_channel_->SetMethodCallHandler(nullptr);
    protection_channel_.reset();
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == WM_ACTIVATEAPP && wparam == FALSE) StopVoiceNote();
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
