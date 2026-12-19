#include "flutter_window.h"

#include <optional>
#include "resource.h"
#include <shellapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

namespace {
constexpr UINT kTrayMessage = WM_APP + 36;
NOTIFYICONDATAW TrayInfo(HWND window) {
  NOTIFYICONDATAW info{};
  info.cbSize = sizeof(info);
  info.hWnd = window;
  info.uID = 1;
  return info;
}

template <size_t N>
void CopyPreview(wchar_t (&dest)[N], const std::string& value) {
  int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.c_str(), -1, nullptr, 0);
  if (count < 1 || count > 2048) return;
  std::wstring text(count, 0);
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, value.c_str(), -1, text.data(), count);
  wcsncpy_s(dest, N, text.c_str(), _TRUNCATE);
}
}  // namespace

bool FlutterWindow::SetTray(bool enable) {
  if (enable == tray_visible_) return true;
  auto info = TrayInfo(GetHandle());
  if (!enable) {
    Shell_NotifyIconW(NIM_DELETE, &info);
    tray_visible_ = false;
    return true;
  }
  info.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  info.uCallbackMessage = kTrayMessage;
  info.hIcon = LoadIconW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  wcscpy_s(info.szTip, L"AI 伴侣");
  tray_visible_ = Shell_NotifyIconW(NIM_ADD, &info) != FALSE;
  return tray_visible_;
}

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
  DragAcceptFiles(GetHandle(), TRUE);
  using Value = flutter::EncodableValue;
  notifications_ = std::make_unique<flutter::MethodChannel<Value>>(
      flutter_controller_->engine()->messenger(), "companion/notifications",
      &flutter::StandardMethodCodec::GetInstance());
  notifications_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* args = call.arguments();
    if (args && call.method_name() == "tray") {
      const auto* flag = std::get_if<bool>(args);
      keep_running_ = flag && *flag && SetTray(true);
      if (!keep_running_) {
        if (!IsWindowVisible(GetHandle())) ShowWindow(GetHandle(), SW_RESTORE);
        SetTray(false);
      }
      result->Success(Value(keep_running_));
    } else if (args && call.method_name() == "notify") {
      const auto* text = std::get_if<std::string>(args);
      if (!text || !SetTray(true)) {result->Success(Value(false)); return;}
      auto info = TrayInfo(GetHandle());
      info.uFlags = NIF_INFO;
      info.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
      wcscpy_s(info.szInfoTitle, L"AI 伴侣");
      CopyPreview(info.szInfo, *text);
      result->Success(Value(Shell_NotifyIconW(NIM_MODIFY, &info) != FALSE));
    } else {
      result->NotImplemented();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!headless_) {
      this->Show();
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  SetTray(false);
  notifications_.reset();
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

  static const UINT restart = RegisterWindowMessageW(L"TaskbarCreated");
  if (message == restart && tray_visible_) {
    tray_visible_ = false;
    if (!SetTray(true)) ShowWindow(hwnd, SW_RESTORE);
  }
  switch (message) {
    case WM_CLOSE:
      if (keep_running_ && tray_visible_) {
        ShowWindow(hwnd, SW_HIDE);
        if (notifications_) notifications_->InvokeMethod("hidden", nullptr);
        return 0;
      }
      break;
    case kTrayMessage: {
      if (!notifications_) return 0;
      if (lparam == WM_RBUTTONUP) {
        POINT pt{};
        GetCursorPos(&pt);
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, 1, L"打开 AI 伴侣");
        AppendMenuW(menu, MF_STRING, 2, L"暂停主动消息");
        AppendMenuW(menu, MF_STRING, 3, L"完全退出");
        SetForegroundWindow(hwnd);
        const auto choice=TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd, nullptr);
        DestroyMenu(menu);
        if (choice == 2) notifications_->InvokeMethod("pause", nullptr);
        if (choice == 3) {keep_running_=false; PostMessageW(hwnd, WM_CLOSE, 0, 0);}
        if (choice != 1) return 0;
      } else if (lparam != WM_LBUTTONUP && lparam != NIN_BALLOONUSERCLICK) {
        return 0;
      }
      ShowWindow(hwnd, SW_RESTORE);
      SetForegroundWindow(hwnd);
      notifications_->InvokeMethod(lparam == NIN_BALLOONUSERCLICK ? "open" : "visible", nullptr);
      return 0;
    }
    case WM_DROPFILES: {
      HDROP drop = reinterpret_cast<HDROP>(wparam);
      flutter::EncodableList names;
      const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
      for (UINT i = 0; i < count && i < 8; ++i) {
        const UINT size = DragQueryFileW(drop, i, nullptr, 0);
        if (size == 0 || size > 32767) continue;
        std::wstring path(size + 1, L'\0');
        if (DragQueryFileW(drop, i, path.data(), size + 1) != size) continue;
        // Only a preview label crosses the channel, never a path or file contents.
        const auto start = path.find_last_of(L"\\/") + 1;
        names.emplace_back(Utf8FromUtf16(path.c_str() + start));
      }
      DragFinish(drop);
      if (flutter_controller_ && !names.empty()) {
        flutter::MethodChannel<flutter::EncodableValue> channel(
            flutter_controller_->engine()->messenger(), "companion/files",
            &flutter::StandardMethodCodec::GetInstance());
        channel.InvokeMethod("preview", std::make_unique<flutter::EncodableValue>(names));
      }
      return 0;
    }
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
