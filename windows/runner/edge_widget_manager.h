#ifndef RUNNER_EDGE_WIDGET_MANAGER_H_
#define RUNNER_EDGE_WIDGET_MANAGER_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

/// Gerencia a janela nativa em meia-lua na borda esquerda da tela do Windows.
///
/// Fica oculta por padrão e desliza suavemente quando o ponteiro do mouse
/// encosta na extremidade esquerda da área útil do monitor dentro da faixa
/// vertical configurada (top, middle ou bottom).
class EdgeWidgetManager {
 public:
  EdgeWidgetManager() = default;
  ~EdgeWidgetManager();

  EdgeWidgetManager(const EdgeWidgetManager&) = delete;
  EdgeWidgetManager& operator=(const EdgeWidgetManager&) = delete;

  bool Initialize(HWND main_hwnd, flutter::BinaryMessenger* messenger);
  void Shutdown();

 private:
  enum class Position { kTop, kMiddle, kBottom };

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept;
  LRESULT HandleMessage(HWND hwnd, UINT message, WPARAM wparam,
                        LPARAM lparam) noexcept;

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void UpdatePollingTimer();
  void OnTimerTick();
  void RenderHalfMoon();
  void HideHalfMoonImmediate();
  void NotifyOpenFromEdge();

  bool ComputeWorkAreaLogical(double* left, double* top, double* width,
                              double* height) const;
  void ComputeWindowRectPhysical(RECT* out_work, int* out_x, int* out_y,
                                 int* out_w, int* out_h, double* out_scale) const;

  static Position ParsePosition(const std::string& raw);
  static UINT GetWindowDpiSafe(HWND hwnd);

  HWND main_hwnd_ = nullptr;
  HWND hwnd_ = nullptr;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_started_ = false;
  bool class_registered_ = false;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;

  bool enabled_ = false;
  Position position_ = Position::kMiddle;
  bool is_connected_ = false;
  bool is_dark_ = true;
  bool main_expanded_ = false;

  bool window_shown_ = false;
  bool target_visible_ = false;
  bool is_hovering_ = false;
  int hide_grace_ticks_ = 0;
  double reveal_progress_ = 0.0;
  double hover_progress_ = 0.0;
  UINT current_timer_ms_ = 0;
};

#endif  // RUNNER_EDGE_WIDGET_MANAGER_H_
