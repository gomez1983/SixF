#include "edge_widget_manager.h"

#include <objidl.h>
#include <algorithm>
#include <cmath>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus
#include <gdiplus.h>

namespace {

constexpr wchar_t kHalfMoonClassName[] = L"SixFEdgeHalfMoonWindow";
constexpr UINT_PTR kEdgeTimerId = 1001;
constexpr UINT kIdleTimerMs = 40;
constexpr UINT kAnimTimerMs = 16;

constexpr double kLogicalWinWidth = 52.0;
constexpr double kLogicalWinHeight = 88.0;
constexpr double kLogicalShapeHeight = 76.0;
constexpr double kLogicalBaseWidth = 30.0;
constexpr double kLogicalHoverExtraWidth = 9.0;
constexpr double kLogicalMarginY = 28.0;

double EaseOutCubic(double t) {
  const double inv = 1.0 - std::clamp(t, 0.0, 1.0);
  return 1.0 - inv * inv * inv;
}

bool GetMapBool(const flutter::EncodableMap& map, const char* key,
                bool fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* val = std::get_if<bool>(&it->second)) {
      return *val;
    }
  }
  return fallback;
}

std::string GetMapString(const flutter::EncodableMap& map, const char* key,
                         const std::string& fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* val = std::get_if<std::string>(&it->second)) {
      return *val;
    }
  }
  return fallback;
}

}  // namespace

EdgeWidgetManager::~EdgeWidgetManager() {
  Shutdown();
}

bool EdgeWidgetManager::Initialize(HWND main_hwnd,
                                   flutter::BinaryMessenger* messenger) {
  main_hwnd_ = main_hwnd;

  Gdiplus::GdiplusStartupInput gdip_input;
  if (!gdiplus_started_) {
    if (Gdiplus::GdiplusStartup(&gdiplus_token_, &gdip_input, nullptr) ==
        Gdiplus::Ok) {
      gdiplus_started_ = true;
    }
  }

  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = EdgeWidgetManager::WndProc;
  wc.hInstance = GetModuleHandle(nullptr);
  wc.lpszClassName = kHalfMoonClassName;
  wc.hCursor = LoadCursor(nullptr, IDC_HAND);
  if (!class_registered_) {
    if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
      class_registered_ = true;
    }
  }

  if (!hwnd_ && class_registered_) {
    hwnd_ = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        kHalfMoonClassName, L"SixFEdgeTrigger", WS_POPUP, 0, 0, 1, 1, nullptr,
        nullptr, GetModuleHandle(nullptr), this);
  }

  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "sixf/edge_widget",
      &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) { HandleMethodCall(call, std::move(result)); });

  return hwnd_ != nullptr;
}

void EdgeWidgetManager::Shutdown() {
  if (hwnd_) {
    KillTimer(hwnd_, kEdgeTimerId);
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  current_timer_ms_ = 0;
  window_shown_ = false;
  target_visible_ = false;
  is_hovering_ = false;
  reveal_progress_ = 0.0;
  hover_progress_ = 0.0;

  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
  if (gdiplus_started_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_started_ = false;
    gdiplus_token_ = 0;
  }
  main_hwnd_ = nullptr;
}

EdgeWidgetManager::Position EdgeWidgetManager::ParsePosition(
    const std::string& raw) {
  if (raw == "top") return Position::kTop;
  if (raw == "bottom") return Position::kBottom;
  return Position::kMiddle;
}

UINT EdgeWidgetManager::GetWindowDpiSafe(HWND hwnd) {
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32) {
    using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
    auto fn = reinterpret_cast<GetDpiForWindowFn>(
        GetProcAddress(user32, "GetDpiForWindow"));
    if (fn && hwnd) {
      const UINT dpi = fn(hwnd);
      if (dpi >= 96) return dpi;
    }
  }
  HDC hdc = GetDC(nullptr);
  const int dpi = hdc ? GetDeviceCaps(hdc, LOGPIXELSX) : 96;
  if (hdc) ReleaseDC(nullptr, hdc);
  return dpi >= 96 ? static_cast<UINT>(dpi) : 96u;
}

void EdgeWidgetManager::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();

  if (method == "configure") {
    if (const auto* map =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      enabled_ = GetMapBool(*map, "enabled", enabled_);
      position_ = ParsePosition(GetMapString(*map, "position", "middle"));
      is_connected_ = GetMapBool(*map, "connected", is_connected_);
      is_dark_ = GetMapBool(*map, "dark", is_dark_);
      main_expanded_ = GetMapBool(*map, "mainExpanded", main_expanded_);
    }

    if (!enabled_ || main_expanded_) {
      HideHalfMoonImmediate();
    } else if (window_shown_) {
      RenderHalfMoon();
    }
    UpdatePollingTimer();
    result->Success();
    return;
  }

  if (method == "setMainExpanded") {
    if (const auto* map =
            std::get_if<flutter::EncodableMap>(call.arguments())) {
      main_expanded_ = GetMapBool(*map, "expanded", main_expanded_);
    }
    if (main_expanded_) {
      HideHalfMoonImmediate();
    }
    UpdatePollingTimer();
    result->Success();
    return;
  }

  if (method == "getWorkArea") {
    double left = 0.0, top = 0.0, width = 0.0, height = 0.0;
    if (ComputeWorkAreaLogical(&left, &top, &width, &height)) {
      flutter::EncodableMap out;
      out[flutter::EncodableValue("left")] = flutter::EncodableValue(left);
      out[flutter::EncodableValue("top")] = flutter::EncodableValue(top);
      out[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
      out[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
      result->Success(flutter::EncodableValue(out));
    } else {
      result->Success();
    }
    return;
  }

  if (method == "isForegroundOwnedByApp") {
    HWND fg = GetForegroundWindow();
    bool owned = false;
    if (fg != nullptr) {
      DWORD fg_pid = 0;
      GetWindowThreadProcessId(fg, &fg_pid);
      owned = (fg_pid == GetCurrentProcessId());
    }
    result->Success(flutter::EncodableValue(owned));
    return;
  }

  result->NotImplemented();
}

bool EdgeWidgetManager::ComputeWorkAreaLogical(double* left, double* top,
                                               double* width,
                                               double* height) const {
  RECT work{};
  int wx = 0, wy = 0, ww = 0, wh = 0;
  double scale = 1.0;
  ComputeWindowRectPhysical(&work, &wx, &wy, &ww, &wh, &scale);
  if (work.right <= work.left || work.bottom <= work.top) return false;

  *left = static_cast<double>(work.left) / scale;
  *top = static_cast<double>(work.top) / scale;
  *width = static_cast<double>(work.right - work.left) / scale;
  *height = static_cast<double>(work.bottom - work.top) / scale;
  return true;
}

void EdgeWidgetManager::ComputeWindowRectPhysical(RECT* out_work, int* out_x,
                                                  int* out_y, int* out_w,
                                                  int* out_h,
                                                  double* out_scale) const {
  HWND ref_hwnd = main_hwnd_ ? main_hwnd_ : hwnd_;
  HMONITOR monitor = MonitorFromWindow(ref_hwnd, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO mi{};
  mi.cbSize = sizeof(mi);
  if (!GetMonitorInfoW(monitor, &mi)) {
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &mi.rcWork, 0);
  }
  *out_work = mi.rcWork;

  const UINT dpi = GetWindowDpiSafe(ref_hwnd);
  const double scale = static_cast<double>(dpi) / 96.0;
  *out_scale = scale;

  const int win_w = static_cast<int>(std::lround(kLogicalWinWidth * scale));
  const int win_h = static_cast<int>(std::lround(kLogicalWinHeight * scale));
  const int margin_y = static_cast<int>(std::lround(kLogicalMarginY * scale));
  const int work_h = mi.rcWork.bottom - mi.rcWork.top;

  int y = mi.rcWork.top + (work_h - win_h) / 2;
  if (position_ == Position::kTop) {
    y = mi.rcWork.top + margin_y;
  } else if (position_ == Position::kBottom) {
    y = mi.rcWork.bottom - win_h - margin_y;
  }
  y = std::clamp(y, static_cast<int>(mi.rcWork.top),
                 std::max(static_cast<int>(mi.rcWork.top),
                          static_cast<int>(mi.rcWork.bottom - win_h)));

  *out_x = static_cast<int>(mi.rcWork.left);
  *out_y = y;
  *out_w = win_w;
  *out_h = win_h;
}

void EdgeWidgetManager::UpdatePollingTimer() {
  if (!hwnd_) return;
  if (!enabled_ || main_expanded_) {
    if (current_timer_ms_ != 0) {
      KillTimer(hwnd_, kEdgeTimerId);
      current_timer_ms_ = 0;
    }
    return;
  }

  const bool animating =
      window_shown_ || target_visible_ || reveal_progress_ > 0.001 ||
      (is_hovering_ && hover_progress_ < 0.999) ||
      (!is_hovering_ && hover_progress_ > 0.001);
  const UINT desired = animating ? kAnimTimerMs : kIdleTimerMs;

  if (current_timer_ms_ != desired) {
    SetTimer(hwnd_, kEdgeTimerId, desired, nullptr);
    current_timer_ms_ = desired;
  }
}

void EdgeWidgetManager::HideHalfMoonImmediate() {
  target_visible_ = false;
  is_hovering_ = false;
  hide_grace_ticks_ = 0;
  reveal_progress_ = 0.0;
  hover_progress_ = 0.0;
  if (window_shown_ && hwnd_) {
    ShowWindow(hwnd_, SW_HIDE);
    window_shown_ = false;
  }
  UpdatePollingTimer();
}

void EdgeWidgetManager::OnTimerTick() {
  if (!hwnd_ || !enabled_ || main_expanded_) {
    HideHalfMoonImmediate();
    return;
  }

  RECT work{};
  int win_x = 0, win_y = 0, win_w = 0, win_h = 0;
  double scale = 1.0;
  ComputeWindowRectPhysical(&work, &win_x, &win_y, &win_w, &win_h, &scale);

  POINT pt{};
  if (!GetCursorPos(&pt)) return;

  const int edge_threshold = static_cast<int>(std::lround(4.0 * scale));
  const int band_pad = static_cast<int>(std::lround(22.0 * scale));
  const int band_top = win_y - band_pad;
  const int band_bottom = win_y + win_h + band_pad;

  const bool on_hot_edge = (pt.x >= work.left - 2) &&
                           (pt.x <= work.left + edge_threshold) &&
                           (pt.y >= band_top) && (pt.y <= band_bottom);

  const double cur_shape_w =
      (kLogicalBaseWidth + kLogicalHoverExtraWidth * hover_progress_) *
      EaseOutCubic(reveal_progress_) * scale;
  const int hit_w = static_cast<int>(std::lround(cur_shape_w + 10.0 * scale));
  const bool over_half_moon =
      window_shown_ && (pt.x >= win_x - 2) && (pt.x <= win_x + hit_w) &&
      (pt.y >= win_y) && (pt.y <= win_y + win_h);

  if (on_hot_edge || over_half_moon) {
    target_visible_ = true;
    is_hovering_ = over_half_moon;
    hide_grace_ticks_ = 16;  // ~250ms em 16ms/tick antes de recolher ao sair
  } else {
    is_hovering_ = false;
    if (hide_grace_ticks_ > 0) {
      --hide_grace_ticks_;
    } else {
      target_visible_ = false;
    }
  }

  const double reveal_step = 0.14;
  const double hover_step = 0.16;
  const double prev_reveal = reveal_progress_;
  const double prev_hover = hover_progress_;

  if (target_visible_) {
    reveal_progress_ = std::min(1.0, reveal_progress_ + reveal_step);
  } else {
    reveal_progress_ = std::max(0.0, reveal_progress_ - reveal_step);
  }

  if (is_hovering_ && target_visible_) {
    hover_progress_ = std::min(1.0, hover_progress_ + hover_step);
  } else {
    hover_progress_ = std::max(0.0, hover_progress_ - hover_step);
  }

  if (target_visible_ && !window_shown_) {
    SetWindowPos(hwnd_, HWND_TOPMOST, win_x, win_y, win_w, win_h,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW);
    window_shown_ = true;
    RenderHalfMoon();
  } else if (window_shown_) {
    if (reveal_progress_ <= 0.001 && !target_visible_) {
      ShowWindow(hwnd_, SW_HIDE);
      window_shown_ = false;
    } else if (std::abs(reveal_progress_ - prev_reveal) > 0.0001 ||
               std::abs(hover_progress_ - prev_hover) > 0.0001) {
      SetWindowPos(hwnd_, HWND_TOPMOST, win_x, win_y, win_w, win_h,
                   SWP_NOACTIVATE | SWP_NOZORDER);
      RenderHalfMoon();
    }
  }

  UpdatePollingTimer();
}

void EdgeWidgetManager::RenderHalfMoon() {
  if (!hwnd_ || !gdiplus_started_ || !window_shown_) return;

  RECT work{};
  int win_x = 0, win_y = 0, win_w = 0, win_h = 0;
  double scale = 1.0;
  ComputeWindowRectPhysical(&work, &win_x, &win_y, &win_w, &win_h, &scale);
  if (win_w <= 0 || win_h <= 0) return;

  const double eased_reveal = EaseOutCubic(reveal_progress_);
  const double eased_hover = EaseOutCubic(hover_progress_);
  const Gdiplus::REAL shape_w = static_cast<Gdiplus::REAL>(
      (kLogicalBaseWidth + kLogicalHoverExtraWidth * eased_hover) *
      eased_reveal * scale);
  if (shape_w < 1.5f) return;

  const Gdiplus::REAL shape_h =
      static_cast<Gdiplus::REAL>(kLogicalShapeHeight * scale);
  const Gdiplus::REAL shape_y =
      (static_cast<Gdiplus::REAL>(win_h) - shape_h) * 0.5f;

  Gdiplus::Bitmap bmp(win_w, win_h, PixelFormat32bppPARGB);
  Gdiplus::Graphics g(&bmp);
  g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
  g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
  g.Clear(Gdiplus::Color(0, 0, 0, 0));

  // Sombra suave na borda curva
  for (int i = 2; i >= 1; --i) {
    const Gdiplus::REAL pad = static_cast<Gdiplus::REAL>(i * 2.0 * scale);
    Gdiplus::GraphicsPath shadow_path;
    shadow_path.AddArc(-shape_w - pad, shape_y - pad * 0.5f,
                       (shape_w + pad) * 2.0f, shape_h + pad, -90.0f, 180.0f);
    shadow_path.CloseFigure();
    const BYTE s_alpha = static_cast<BYTE>((i == 2 ? 22 : 42) * eased_reveal);
    Gdiplus::SolidBrush shadow_brush(Gdiplus::Color(s_alpha, 0, 0, 0));
    g.FillPath(&shadow_brush, &shadow_path);
  }

  // Corpo da meia-lua colado na borda esquerda (x = 0)
  Gdiplus::GraphicsPath body_path;
  body_path.AddArc(-shape_w, shape_y, shape_w * 2.0f, shape_h, -90.0f, 180.0f);
  body_path.CloseFigure();

  const BYTE base_alpha = static_cast<BYTE>(
      std::lround((220.0 + 25.0 * eased_hover) * eased_reveal));
  Gdiplus::Color fill_color =
      is_dark_
          ? Gdiplus::Color(
                base_alpha,
                static_cast<BYTE>(std::lround(26.0 + 22.0 * eased_hover)),
                static_cast<BYTE>(std::lround(26.0 + 22.0 * eased_hover)),
                static_cast<BYTE>(std::lround(25.0 + 22.0 * eased_hover)))
          : Gdiplus::Color(
                base_alpha,
                static_cast<BYTE>(std::lround(247.0 - 16.0 * eased_hover)),
                static_cast<BYTE>(std::lround(247.0 - 16.0 * eased_hover)),
                static_cast<BYTE>(std::lround(246.0 - 16.0 * eased_hover)));

  Gdiplus::SolidBrush body_brush(fill_color);
  g.FillPath(&body_brush, &body_path);

  // Contorno sutil ao longo do arco
  const BYTE border_alpha = static_cast<BYTE>(
      std::lround((is_dark_ ? 65.0 : 45.0) * eased_reveal));
  Gdiplus::Color border_color =
      is_dark_ ? Gdiplus::Color(border_alpha, 255, 255, 255)
               : Gdiplus::Color(border_alpha, 20, 20, 20);
  Gdiplus::Pen border_pen(border_color, static_cast<Gdiplus::REAL>(1.1 * scale));
  g.DrawArc(&border_pen, -shape_w, shape_y, shape_w * 2.0f, shape_h, -90.0f,
            180.0f);

  // Conteúdo interno (marca 6F, LED de status e seta sutil)
  if (eased_reveal > 0.35) {
    const double content_alpha_f =
        std::clamp((eased_reveal - 0.35) / 0.65, 0.0, 1.0);

    // LED de conexão da TV
    const Gdiplus::REAL dot_d = static_cast<Gdiplus::REAL>(6.0 * scale);
    const Gdiplus::REAL dot_x =
        std::max(static_cast<Gdiplus::REAL>(4.0 * scale),
                 shape_w * 0.44f - dot_d * 0.5f);
    const Gdiplus::REAL dot_y = shape_y + static_cast<Gdiplus::REAL>(14.0 * scale);
    const BYTE dot_alpha = static_cast<BYTE>(std::lround(255.0 * content_alpha_f));
    Gdiplus::Color dot_color =
        is_connected_ ? Gdiplus::Color(dot_alpha, 56, 188, 55)
                      : Gdiplus::Color(dot_alpha, 142, 142, 137);
    Gdiplus::SolidBrush dot_brush(dot_color);
    g.FillEllipse(&dot_brush, dot_x, dot_y, dot_d, dot_d);

    // Seta indicativa "›" (destaca no hover)
    const Gdiplus::REAL cx =
        std::max(static_cast<Gdiplus::REAL>(7.0 * scale),
                 shape_w * 0.48f + static_cast<Gdiplus::REAL>(2.0 * eased_hover * scale));
    const Gdiplus::REAL cy = shape_y + shape_h * 0.52f;
    const Gdiplus::REAL arm = static_cast<Gdiplus::REAL>((4.2 + 0.8 * eased_hover) * scale);
    const BYTE chevron_alpha = static_cast<BYTE>(
        std::lround((190.0 + 65.0 * eased_hover) * content_alpha_f));
    Gdiplus::Color ink =
        is_dark_ ? Gdiplus::Color(chevron_alpha, 242, 242, 239)
                 : Gdiplus::Color(chevron_alpha, 20, 20, 20);
    Gdiplus::Pen chevron_pen(ink, static_cast<Gdiplus::REAL>(1.9 * scale));
    chevron_pen.SetStartCap(Gdiplus::LineCapRound);
    chevron_pen.SetEndCap(Gdiplus::LineCapRound);
    chevron_pen.SetLineJoin(Gdiplus::LineJoinRound);

    Gdiplus::PointF pts[3] = {
        Gdiplus::PointF(cx - arm * 0.45f, cy - arm),
        Gdiplus::PointF(cx + arm * 0.55f, cy),
        Gdiplus::PointF(cx - arm * 0.45f, cy + arm),
    };
    g.DrawLines(&chevron_pen, pts, 3);

    // Pequena sigla "6F" discreta na parte inferior da meia-lua
    const BYTE text_alpha = static_cast<BYTE>(
        std::lround((155.0 + 80.0 * eased_hover) * content_alpha_f));
    Gdiplus::Color text_color =
        is_dark_ ? Gdiplus::Color(text_alpha, 220, 220, 215)
                 : Gdiplus::Color(text_alpha, 65, 65, 64);
    Gdiplus::FontFamily font_family(L"Segoe UI");
    Gdiplus::Font font(&font_family, static_cast<Gdiplus::REAL>(8.0 * scale),
                       Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush text_brush(text_color);
    Gdiplus::StringFormat fmt;
    fmt.SetAlignment(Gdiplus::StringAlignmentCenter);
    fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    Gdiplus::RectF text_rect(
        static_cast<Gdiplus::REAL>(1.0 * scale),
        shape_y + shape_h - static_cast<Gdiplus::REAL>(22.0 * scale),
        std::max(static_cast<Gdiplus::REAL>(14.0 * scale), shape_w * 0.85f),
        static_cast<Gdiplus::REAL>(14.0 * scale));
    g.DrawString(L"6F", -1, &font, text_rect, &fmt, &text_brush);
  }

  HDC screen_dc = GetDC(nullptr);
  HDC mem_dc = CreateCompatibleDC(screen_dc);
  HBITMAP hbmp = nullptr;
  if (bmp.GetHBITMAP(Gdiplus::Color(0, 0, 0, 0), &hbmp) == Gdiplus::Ok &&
      hbmp != nullptr) {
    HGDIOBJ old_obj = SelectObject(mem_dc, hbmp);
    POINT pt_src{0, 0};
    POINT pt_dst{win_x, win_y};
    SIZE size_wnd{win_w, win_h};
    BLENDFUNCTION blend{};
    blend.BlendOp = AC_SRC_OVER;
    blend.SourceConstantAlpha = 255;
    blend.AlphaFormat = AC_SRC_ALPHA;

    UpdateLayeredWindow(hwnd_, screen_dc, &pt_dst, &size_wnd, mem_dc, &pt_src,
                        0, &blend, ULW_ALPHA);
    SelectObject(mem_dc, old_obj);
    DeleteObject(hbmp);
  }
  DeleteDC(mem_dc);
  ReleaseDC(nullptr, screen_dc);
}

void EdgeWidgetManager::NotifyOpenFromEdge() {
  if (!channel_) return;
  main_expanded_ = true;
  HideHalfMoonImmediate();

  double left = 0.0, top = 0.0, width = 0.0, height = 0.0;
  flutter::EncodableMap args;
  if (ComputeWorkAreaLogical(&left, &top, &width, &height)) {
    args[flutter::EncodableValue("left")] = flutter::EncodableValue(left);
    args[flutter::EncodableValue("top")] = flutter::EncodableValue(top);
    args[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
    args[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
  }

  channel_->InvokeMethod(
      "openFromEdge",
      std::make_unique<flutter::EncodableValue>(flutter::EncodableMap(args)));
}

LRESULT CALLBACK EdgeWidgetManager::WndProc(HWND hwnd, UINT message,
                                            WPARAM wparam,
                                            LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCT*>(lparam);
    auto* self = static_cast<EdgeWidgetManager*>(cs->lpCreateParams);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }

  auto* self =
      reinterpret_cast<EdgeWidgetManager*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (self) {
    return self->HandleMessage(hwnd, message, wparam, lparam);
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}

LRESULT EdgeWidgetManager::HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                                         LPARAM lparam) noexcept {
  switch (message) {
    case WM_TIMER:
      if (wparam == kEdgeTimerId) {
        OnTimerTick();
        return 0;
      }
      break;
    case WM_SETCURSOR:
      SetCursor(LoadCursor(nullptr, IDC_HAND));
      return TRUE;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_LBUTTONUP:
      if (enabled_ && !main_expanded_ && reveal_progress_ > 0.15) {
        NotifyOpenFromEdge();
      }
      return 0;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}
