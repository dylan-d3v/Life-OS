#include "flutter_window.h"

#include <flutter/method_call.h>
#include <flutter/standard_method_codec.h>
#include <mmsystem.h>
#include <roapi.h>
#include <userconsentverifierinterop.h>
#include <windows.security.credentials.ui.h>
#include <winstring.h>
#include <wrl.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

using ABI::Windows::Foundation::IAsyncOperation;
using ABI::Windows::Foundation::IAsyncOperationCompletedHandler;
using ABI::Windows::Security::Credentials::UI::IUserConsentVerifierStatics;
using ABI::Windows::Security::Credentials::UI::UserConsentVerificationResult;
using ABI::Windows::Security::Credentials::UI::
    UserConsentVerificationResult_Canceled;
using ABI::Windows::Security::Credentials::UI::
    UserConsentVerificationResult_Verified;
using ABI::Windows::Security::Credentials::UI::UserConsentVerifierAvailability;
using ABI::Windows::Security::Credentials::UI::
    UserConsentVerifierAvailability_Available;
using ABI::Windows::Security::Credentials::UI::
    UserConsentVerifierAvailability_DeviceNotPresent;
using ABI::Windows::Security::Credentials::UI::
    UserConsentVerifierAvailability_NotConfiguredForUser;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

std::wstring Utf16FromUtf8(const std::string& utf8_string) {
  if (utf8_string.empty()) {
    return std::wstring();
  }
  int target_length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8_string.data(),
      static_cast<int>(utf8_string.length()), nullptr, 0);
  if (target_length == 0) {
    return std::wstring();
  }
  std::wstring utf16_string(static_cast<size_t>(target_length), L'\0');
  int converted_length = ::MultiByteToWideChar(
      CP_UTF8, MB_ERR_INVALID_CHARS, utf8_string.data(),
      static_cast<int>(utf8_string.length()), utf16_string.data(),
      target_length);
  if (converted_length == 0) {
    return std::wstring();
  }
  return utf16_string;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterNativeSystemChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  ::PlaySoundA(nullptr, nullptr, 0);
  active_preview_wav_.clear();
  native_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::RegisterNativeSystemChannel() {
  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.example.life_os/native_system",
          &flutter::StandardMethodCodec::GetInstance());

  native_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "checkBiometricAvailability") {
          CheckWindowsHelloAvailability(std::move(result));
          return;
        }
        if (call.method_name() == "authenticateBiometric") {
          std::string reason =
              "Verifica tu identidad con Windows Hello para continuar en Life-OS";
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("reason"));
            if (it != args->end()) {
              if (const auto* str = std::get_if<std::string>(&it->second)) {
                if (!str->empty()) {
                  reason = *str;
                }
              }
            }
          }
          RequestWindowsHelloVerification(reason, std::move(result));
          return;
        }
        if (call.method_name() == "playWavPreview") {
          if (const auto* args =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("bytes"));
            if (it != args->end()) {
              if (const auto* bytes =
                      std::get_if<std::vector<uint8_t>>(&it->second)) {
                ::PlaySoundA(nullptr, nullptr, 0);
                active_preview_wav_ = *bytes;
                if (!active_preview_wav_.empty()) {
                  ::PlaySoundA(
                      reinterpret_cast<LPCSTR>(active_preview_wav_.data()),
                      nullptr, SND_MEMORY | SND_ASYNC | SND_NODEFAULT);
                }
                result->Success(flutter::EncodableValue(true));
                return;
              }
            }
          }
          result->Success(flutter::EncodableValue(false));
          return;
        }
        if (call.method_name() == "stopWavPreview") {
          ::PlaySoundA(nullptr, nullptr, 0);
          active_preview_wav_.clear();
          result->Success(flutter::EncodableValue(true));
          return;
        }
        result->NotImplemented();
      });
}

void FlutterWindow::CheckWindowsHelloAvailability(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  ComPtr<IUserConsentVerifierStatics> statics;
  HRESULT hr = RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_Security_Credentials_UI_UserConsentVerifier)
          .Get(),
      IID_PPV_ARGS(&statics));
  if (FAILED(hr) || !statics) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("available")] = flutter::EncodableValue(false);
    map[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    map[flutter::EncodableValue("label")] =
        flutter::EncodableValue("Windows Hello");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  ComPtr<IAsyncOperation<UserConsentVerifierAvailability>> op;
  hr = statics->CheckAvailabilityAsync(&op);
  if (FAILED(hr) || !op) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("available")] = flutter::EncodableValue(false);
    map[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unavailable");
    map[flutter::EncodableValue("label")] =
        flutter::EncodableValue("Windows Hello");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  auto shared_result = std::shared_ptr<
      flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

  op->put_Completed(
      Callback<IAsyncOperationCompletedHandler<UserConsentVerifierAvailability>>(
          [shared_result](
              IAsyncOperation<UserConsentVerifierAvailability>* async_op,
              AsyncStatus status) -> HRESULT {
            UserConsentVerifierAvailability availability =
                UserConsentVerifierAvailability_DeviceNotPresent;
            if (status == AsyncStatus::Completed && async_op != nullptr) {
              async_op->GetResults(&availability);
            }
            bool is_available =
                (availability == UserConsentVerifierAvailability_Available);
            std::string status_str = "unavailable";
            if (is_available) {
              status_str = "available";
            } else if (availability ==
                       UserConsentVerifierAvailability_NotConfiguredForUser) {
              status_str = "not_enrolled";
            } else if (availability ==
                       UserConsentVerifierAvailability_DeviceNotPresent) {
              status_str = "no_hardware";
            }

            flutter::EncodableMap map;
            map[flutter::EncodableValue("available")] =
                flutter::EncodableValue(is_available);
            map[flutter::EncodableValue("status")] =
                flutter::EncodableValue(status_str);
            map[flutter::EncodableValue("label")] =
                flutter::EncodableValue("Windows Hello");
            shared_result->Success(flutter::EncodableValue(map));
            return S_OK;
          })
          .Get());
}

void FlutterWindow::RequestWindowsHelloVerification(
    const std::string& reason,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND hwnd = GetHandle();
  if (hwnd != nullptr) {
    ::SetForegroundWindow(hwnd);
  }

  ComPtr<IUserConsentVerifierInterop> interop;
  HRESULT hr = RoGetActivationFactory(
      HStringReference(
          RuntimeClass_Windows_Security_Credentials_UI_UserConsentVerifier)
          .Get(),
      IID_PPV_ARGS(&interop));
  if (FAILED(hr) || !interop) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("authenticated")] =
        flutter::EncodableValue(false);
    map[flutter::EncodableValue("error")] = flutter::EncodableValue(
        "No se pudo inicializar Windows Hello en este equipo.");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  std::wstring wide_reason = Utf16FromUtf8(reason);
  HSTRING hstring_reason = nullptr;
  WindowsCreateString(wide_reason.c_str(),
                      static_cast<UINT32>(wide_reason.length()),
                      &hstring_reason);

  ComPtr<IAsyncOperation<UserConsentVerificationResult>> op;
  hr = interop->RequestVerificationForWindowAsync(hwnd, hstring_reason,
                                                  IID_PPV_ARGS(&op));
  if (hstring_reason != nullptr) {
    WindowsDeleteString(hstring_reason);
  }

  if (FAILED(hr) || !op) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("authenticated")] =
        flutter::EncodableValue(false);
    map[flutter::EncodableValue("error")] = flutter::EncodableValue(
        "No se pudo abrir el diálogo de Windows Hello.");
    result->Success(flutter::EncodableValue(map));
    return;
  }

  auto shared_result = std::shared_ptr<
      flutter::MethodResult<flutter::EncodableValue>>(std::move(result));

  op->put_Completed(
      Callback<IAsyncOperationCompletedHandler<UserConsentVerificationResult>>(
          [shared_result](
              IAsyncOperation<UserConsentVerificationResult>* async_op,
              AsyncStatus status) -> HRESULT {
            UserConsentVerificationResult verification =
                UserConsentVerificationResult_Canceled;
            if (status == AsyncStatus::Completed && async_op != nullptr) {
              async_op->GetResults(&verification);
            }
            bool verified =
                (verification == UserConsentVerificationResult_Verified);
            flutter::EncodableMap map;
            map[flutter::EncodableValue("authenticated")] =
                flutter::EncodableValue(verified);
            if (!verified) {
              map[flutter::EncodableValue("error")] = flutter::EncodableValue(
                  verification == UserConsentVerificationResult_Canceled
                      ? "Verificación de Windows Hello cancelada."
                      : "No se pudo verificar la identidad con Windows Hello.");
            }
            shared_result->Success(flutter::EncodableValue(map));
            return S_OK;
          })
          .Get());
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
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
