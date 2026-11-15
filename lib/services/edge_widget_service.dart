import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../controllers/remote_controller.dart';

/// Posição vertical permitida para a meia-lua na borda esquerda do Windows.
enum EdgeWidgetPosition {
  top('top', 'Superior'),
  middle('middle', 'Meio'),
  bottom('bottom', 'Inferior');

  final String id;
  final String label;

  const EdgeWidgetPosition(this.id, this.label);

  static EdgeWidgetPosition fromId(String? raw) {
    return EdgeWidgetPosition.values.firstWhere(
      (pos) => pos.id == raw,
      orElse: () => EdgeWidgetPosition.middle,
    );
  }
}

/// Gerencia o widget retrátil em meia-lua na borda esquerda da tela no Windows.
///
/// Quando ativado, o runner nativo monitora a extremidade esquerda da área útil
/// da tela e exibe a meia-lua ao encostar o ponteiro do mouse. Ao clicar, a janela
/// principal do SixF abre em formato vertical ocupando a altura máxima útil da
/// tela e recolhe automaticamente ao perder o foco.
class EdgeWidgetService {
  static const MethodChannel _channel = MethodChannel('sixf/edge_widget');
  static const double expandedWidth = 420.0;

  static final EdgeWidgetService _instance = EdgeWidgetService._internal();
  factory EdgeWidgetService() => _instance;

  EdgeWidgetService._internal({WindowManager? window})
    : _window = window ?? windowManager;

  @visibleForTesting
  EdgeWidgetService.forTest({WindowManager? window})
    : _window = window ?? windowManager;

  final WindowManager _window;

  RemoteController? _controller;
  bool _initialized = false;
  bool _enabled = false;
  EdgeWidgetPosition _position = EdgeWidgetPosition.middle;
  bool _isExpandedFromEdge = false;
  bool _busy = false;
  DateTime _openingGraceUntil = DateTime.fromMillisecondsSinceEpoch(0);

  Rect? _savedNormalBounds;
  bool _savedMaximized = false;
  bool _savedAlwaysOnTop = false;

  bool get isEnabled => _enabled;
  EdgeWidgetPosition get position => _position;
  bool get isExpandedFromEdge => _isExpandedFromEdge;

  bool get _canUseWindowsNative =>
      !kIsWeb &&
      Platform.isWindows &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  void init(RemoteController controller) {
    _controller?.removeListener(_onControllerChanged);
    _controller = controller;
    _enabled = controller.edgeWidgetEnabled;
    _position = controller.edgeWidgetPosition;
    controller.addListener(_onControllerChanged);

    if (_canUseWindowsNative && !_initialized) {
      _channel.setMethodCallHandler(_handleNativeCall);
      _initialized = true;
    }

    syncConfig();
  }

  void _onControllerChanged() {
    final c = _controller;
    if (c == null) return;
    final wasEnabled = _enabled;
    _enabled = c.edgeWidgetEnabled;
    _position = c.edgeWidgetPosition;

    if (wasEnabled && !_enabled) {
      _restoreAfterDisabling();
    }
    syncConfig();
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'openFromEdge':
        final args = call.arguments;
        Rect? workArea;
        if (args is Map) {
          final left = (args['left'] as num?)?.toDouble();
          final top = (args['top'] as num?)?.toDouble();
          final width = (args['width'] as num?)?.toDouble();
          final height = (args['height'] as num?)?.toDouble();
          if (left != null && top != null && width != null && height != null) {
            workArea = Rect.fromLTWH(left, top, width, height);
          }
        }
        await openExpandedFromEdge(workArea);
        break;
      default:
        break;
    }
    return null;
  }

  Future<void> syncConfig() async {
    if (!_canUseWindowsNative) return;
    final c = _controller;
    try {
      await _channel.invokeMethod('configure', <String, dynamic>{
        'enabled': _enabled,
        'position': _position.id,
        'connected': c?.isConnected ?? false,
        'dark': c?.isDarkMode ?? true,
        'mainExpanded': _isExpandedFromEdge,
      });
    } catch (e) {
      debugPrint('[EdgeWidgetService] Erro ao sincronizar config: $e');
    }
  }

  Future<Rect?> _fetchNativeWorkArea() async {
    if (!_canUseWindowsNative) return null;
    try {
      final res = await _channel.invokeMethod<dynamic>('getWorkArea');
      if (res is Map) {
        final left = (res['left'] as num?)?.toDouble();
        final top = (res['top'] as num?)?.toDouble();
        final width = (res['width'] as num?)?.toDouble();
        final height = (res['height'] as num?)?.toDouble();
        if (left != null && top != null && width != null && height != null) {
          return Rect.fromLTWH(left, top, width, height);
        }
      }
    } catch (e) {
      debugPrint('[EdgeWidgetService] Erro ao obter workArea: $e');
    }
    return null;
  }

  Future<bool> _isForegroundOwnedByApp() async {
    if (!_canUseWindowsNative) return false;
    try {
      final owned = await _channel.invokeMethod<bool>('isForegroundOwnedByApp');
      return owned ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _setNativeMainExpanded(bool expanded) async {
    if (!_canUseWindowsNative) return;
    try {
      await _channel.invokeMethod('setMainExpanded', <String, dynamic>{
        'expanded': expanded,
      });
    } catch (_) {}
  }

  /// Expande a janela principal do SixF na borda esquerda com altura máxima útil.
  Future<void> openExpandedFromEdge([Rect? workArea]) async {
    if (_busy) return;
    _busy = true;
    _openingGraceUntil = DateTime.now().add(const Duration(milliseconds: 450));
    try {
      final targetArea = workArea ?? await _fetchNativeWorkArea();
      if (targetArea == null || targetArea.height <= 0 || targetArea.width <= 0) {
        await _window.show();
        await _window.focus();
        return;
      }

      if (!_isExpandedFromEdge && _savedNormalBounds == null) {
        _savedMaximized = await _window.isMaximized();
        _savedAlwaysOnTop = await _window.isAlwaysOnTop();
        if (!_savedMaximized) {
          _savedNormalBounds = await _window.getBounds();
        }
      }

      if (await _window.isMaximized()) {
        await _window.unmaximize();
      }

      final width = expandedWidth
          .clamp(360.0, math.max(360.0, targetArea.width))
          .toDouble();
      final minHeight = math.min(640.0, targetArea.height);
      await _window.setMinimumSize(Size(360, minHeight));
      await _window.setAlwaysOnTop(true);
      await _window.setBounds(
        Rect.fromLTWH(
          targetArea.left,
          targetArea.top,
          width,
          targetArea.height,
        ),
      );

      _isExpandedFromEdge = true;
      await _setNativeMainExpanded(true);
      await _window.show();
      await _window.focus();
    } catch (e) {
      debugPrint('[EdgeWidgetService] Erro ao expandir da borda: $e');
    } finally {
      _busy = false;
    }
  }

  /// Chamado quando a janela do SixF perde o foco no Windows.
  Future<void> handleWindowBlur() async {
    if (!_enabled || _busy) return;
    if (DateTime.now().isBefore(_openingGraceUntil)) return;
    if (await _isForegroundOwnedByApp()) return;
    await collapseToEdge();
  }

  /// Recolhe a janela principal de volta para o gatilho invisível na borda.
  Future<void> collapseToEdge() async {
    if (_busy) return;
    _busy = true;
    try {
      _isExpandedFromEdge = false;
      await _setNativeMainExpanded(false);
      await _window.hide();
    } catch (e) {
      debugPrint('[EdgeWidgetService] Erro ao recolher para a borda: $e');
    } finally {
      _busy = false;
    }
  }

  /// Chamado pelo evento `onWindowClose` quando a janela é fechada para a bandeja.
  Future<void> markHidden() async {
    _isExpandedFromEdge = false;
    await _setNativeMainExpanded(false);
  }

  Future<void> _restoreAfterDisabling() async {
    if (_busy) return;
    _busy = true;
    try {
      final wasExpanded = _isExpandedFromEdge;
      _isExpandedFromEdge = false;
      await _setNativeMainExpanded(false);
      if (_canUseWindowsNative || wasExpanded) {
        await _window.setAlwaysOnTop(_savedAlwaysOnTop);
        await _window.setMinimumSize(const Size(360, 640));
        final bounds = _savedNormalBounds;
        if (bounds != null && wasExpanded) {
          await _window.setBounds(bounds);
        }
        if (_savedMaximized && wasExpanded) {
          await _window.maximize();
        }
      }
      _savedNormalBounds = null;
      _savedMaximized = false;
      _savedAlwaysOnTop = false;
    } catch (e) {
      debugPrint('[EdgeWidgetService] Erro ao restaurar janela normal: $e');
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _controller?.removeListener(_onControllerChanged);
    _controller = null;
    if (_canUseWindowsNative && _initialized) {
      _channel.setMethodCallHandler(null);
      _initialized = false;
    }
  }
}
