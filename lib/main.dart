import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import 'controllers/media_cast_controller.dart';
import 'controllers/remote_controller.dart';
import 'services/deck_bridge_service.dart';
import 'services/edge_widget_service.dart';
import 'services/tray_service.dart';
import 'services/volume_key_service.dart';
import 'ui/theme/app_theme.dart';
import 'ui/views/remote_view.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Player embutido da Biblioteca de mídia (vídeos/áudios no próprio card).
  if (!Platform.environment.containsKey('FLUTTER_TEST')) {
    MediaKit.ensureInitialized();
  }
  if (!kIsWeb &&
      Platform.isWindows &&
      !Platform.environment.containsKey('FLUTTER_TEST')) {
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(440, 860),
        minimumSize: Size(360, 640),
        center: true,
      ),
    );
  }
  runApp(const SixFRemoteApp());
}

/// Aplicação de controle remoto universal inteligente SixF.
class SixFRemoteApp extends StatefulWidget {
  const SixFRemoteApp({super.key});

  @override
  State<SixFRemoteApp> createState() => _SixFRemoteAppState();
}

class _SixFRemoteAppState extends State<SixFRemoteApp>
    with WindowListener, WidgetsBindingObserver {
  late final RemoteController _remoteController;
  late final MediaCastController _mediaCastController;
  DeckBridgeService? _deckBridge;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _remoteController = RemoteController();
    _mediaCastController = MediaCastController();
    _remoteController.addListener(_onControllerChanged);
    VolumeKeyService().init(_remoteController);
    _initDesktopFeatures();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _remoteController.autoReconnectIfNeeded();
    }
  }

  void _initDesktopFeatures() async {
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      try {
        windowManager.addListener(this);
        await windowManager.setPreventClose(true);
        await windowManager.show();
        await windowManager.focus();
      } catch (e) {
        debugPrint('[Desktop] Erro windowManager: $e');
      }
      await _remoteController.ready;
      if (mounted) {
        EdgeWidgetService().init(_remoteController);
        await _startDeckBridge();
      }
    }
    try {
      await TrayService().init(_remoteController);
    } catch (e) {
      debugPrint('[Desktop] Erro TrayService: $e');
    }
  }

  /// Ponte local usada pelo plugin do Ulanzi. Falhar aqui não afeta o app.
  Future<void> _startDeckBridge() async {
    try {
      final bridge = DeckBridgeService(
        _remoteController,
        directory: await getApplicationSupportDirectory(),
      );
      _deckBridge = bridge;
      await bridge.start();
    } catch (e) {
      debugPrint('[Desktop] Erro DeckBridgeService: $e');
    }
  }

  @override
  void onWindowBlur() {
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      EdgeWidgetService().handleWindowBlur();
    }
  }

  @override
  void onWindowClose() async {
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      final isPreventClose = await windowManager.isPreventClose();
      if (isPreventClose) {
        await EdgeWidgetService().markHidden();
        await windowManager.hide();
      }
    }
  }

  void _onControllerChanged() {
    TrayService().updateContextMenu();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!kIsWeb &&
        Platform.isWindows &&
        !Platform.environment.containsKey('FLUTTER_TEST')) {
      windowManager.removeListener(this);
      EdgeWidgetService().dispose();
    }
    unawaited(_deckBridge?.stop());
    VolumeKeyService().dispose();
    _remoteController.removeListener(_onControllerChanged);
    _remoteController.dispose();
    _mediaCastController.dispose();
    TrayService().dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _remoteController),
        ChangeNotifierProvider.value(value: _mediaCastController),
      ],
      child: Consumer<RemoteController>(
        builder: (context, controller, _) {
          return MaterialApp(
            title: 'SixF Remote',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: controller.themeMode,
            home: const RemoteView(),
          );
        },
      ),
    );
  }
}
