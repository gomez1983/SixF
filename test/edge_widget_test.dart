import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sixf_remote/controllers/remote_controller.dart';
import 'package:sixf_remote/services/edge_widget_service.dart';
import 'package:sixf_remote/services/storage_service.dart';
import 'package:sixf_remote/ui/widgets/network_drawer.dart';
import 'package:window_manager/window_manager.dart';

import 'dlna_media_cast_test.dart' show FakeTvDriver;

class _MockWindowManager extends Fake implements WindowManager {
  Rect bounds = const Rect.fromLTWH(100, 80, 440, 860);
  Size minSize = const Size(360, 640);
  bool maximized = false;
  bool onTop = false;
  bool visible = true;
  bool focused = false;

  @override
  Future<Rect> getBounds() async => bounds;

  @override
  Future<bool> isMaximized() async => maximized;

  @override
  Future<bool> isAlwaysOnTop() async => onTop;

  @override
  Future<void> setAlwaysOnTop(bool value) async {
    onTop = value;
  }

  @override
  Future<void> unmaximize() async {
    maximized = false;
  }

  @override
  Future<void> maximize({bool vertically = false}) async {
    maximized = true;
  }

  @override
  Future<void> setMinimumSize(Size size) async {
    minSize = size;
  }

  @override
  Future<void> setBounds(
    Rect? value, {
    Offset? position,
    Size? size,
    bool animate = false,
  }) async {
    if (value != null) bounds = value;
  }

  @override
  Future<void> show({bool inactive = false}) async {
    visible = true;
  }

  @override
  Future<void> hide() async {
    visible = false;
  }

  @override
  Future<void> focus() async {
    focused = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('StorageService persiste estado e posição da meia-lua', () async {
    final storage = StorageService();
    await storage.init();

    expect(storage.getEdgeWidgetEnabled(), isFalse);
    expect(storage.getEdgeWidgetPosition(), 'middle');

    await storage.setEdgeWidgetEnabled(true);
    await storage.setEdgeWidgetPosition('bottom');

    expect(storage.getEdgeWidgetEnabled(), isTrue);
    expect(storage.getEdgeWidgetPosition(), 'bottom');
  });

  test('RemoteController carrega e altera preferências da meia-lua', () async {
    final c1 = RemoteController(
      initialDriver: FakeTvDriver(),
      driverFactory: (_) => FakeTvDriver(),
    );
    await c1.ready;
    expect(c1.edgeWidgetEnabled, isFalse);
    expect(c1.edgeWidgetPosition, EdgeWidgetPosition.middle);

    await c1.setEdgeWidgetEnabled(true);
    await c1.setEdgeWidgetPosition(EdgeWidgetPosition.top);
    c1.dispose();

    final c2 = RemoteController(
      initialDriver: FakeTvDriver(),
      driverFactory: (_) => FakeTvDriver(),
    );
    await c2.ready;
    expect(c2.edgeWidgetEnabled, isTrue);
    expect(c2.edgeWidgetPosition, EdgeWidgetPosition.top);
    c2.dispose();
  });

  test('EdgeWidgetService expande com altura máxima útil e recolhe corretamente', () async {
    final win = _MockWindowManager()..maximized = true;
    final service = EdgeWidgetService.forTest(window: win);

    await service.openExpandedFromEdge(const Rect.fromLTWH(0, 0, 1920, 1032));

    expect(service.isExpandedFromEdge, isTrue);
    expect(win.maximized, isFalse);
    expect(win.onTop, isTrue);
    expect(win.visible, isTrue);
    expect(win.focused, isTrue);
    expect(win.bounds, const Rect.fromLTWH(0, 0, 420, 1032));

    await service.collapseToEdge();
    expect(service.isExpandedFromEdge, isFalse);
    expect(win.visible, isFalse);
  });

  test('EdgeWidgetService restaura geometria normal ao desativar função', () async {
    final win = _MockWindowManager()
      ..bounds = const Rect.fromLTWH(200, 50, 440, 860)
      ..onTop = false;
    final c = RemoteController(
      initialDriver: FakeTvDriver(),
      driverFactory: (_) => FakeTvDriver(),
    );
    await c.ready;
    await c.setEdgeWidgetEnabled(true);

    final service = EdgeWidgetService.forTest(window: win);
    service.init(c);

    await service.openExpandedFromEdge(const Rect.fromLTWH(0, 0, 1920, 1040));
    expect(win.bounds, const Rect.fromLTWH(0, 0, 420, 1040));
    expect(win.onTop, isTrue);

    await c.setEdgeWidgetEnabled(false);
    await Future<void>.delayed(Duration.zero);

    expect(service.isExpandedFromEdge, isFalse);
    expect(win.onTop, isFalse);
    expect(win.bounds, const Rect.fromLTWH(200, 50, 440, 860));

    service.dispose();
    c.dispose();
  });

  testWidgets(
    'NetworkDrawer exibe opção de ativar/desativar meia-lua e seletor de posição no Windows',
    (tester) async {
      if (!Platform.isWindows) return;

      final c = RemoteController(
        initialDriver: FakeTvDriver(),
        driverFactory: (_) => FakeTvDriver(),
      );
      await c.ready;

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: c,
          child: const MaterialApp(
            home: Scaffold(body: NetworkDrawer()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('drawer_edge_widget_switch'));
      await tester.ensureVisible(toggle);
      expect(toggle, findsOneWidget);
      expect(find.byKey(const Key('drawer_edge_pos_top')), findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(c.edgeWidgetEnabled, isTrue);

      final bottomBtn = find.byKey(const Key('drawer_edge_pos_bottom'));
      await tester.ensureVisible(bottomBtn);
      expect(find.byKey(const Key('drawer_edge_pos_top')), findsOneWidget);
      expect(find.byKey(const Key('drawer_edge_pos_middle')), findsOneWidget);
      expect(bottomBtn, findsOneWidget);

      await tester.tap(bottomBtn);
      await tester.pumpAndSettle();
      expect(c.edgeWidgetPosition, EdgeWidgetPosition.bottom);

      c.dispose();
    },
  );
}
