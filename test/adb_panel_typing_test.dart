import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sixf_remote/controllers/remote_controller.dart';
import 'package:sixf_remote/services/drivers/tv_driver.dart';
import 'package:sixf_remote/services/google_tv_apps_adb.dart';
import 'package:sixf_remote/ui/widgets/app_drawer_widget.dart';
import 'package:sixf_remote/ui/widgets/google_tv_adb_dialog.dart';

import 'session_regression_test.dart' show RecordingDriver;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> verifyFieldTyping(
    WidgetTester tester, {
    required bool wasConfigured,
    required ValueKey<String> fieldKey,
  }) async {
    final handled = <LogicalKeyboardKey>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          autofocus: true,
          onKeyEvent: (node, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            final ctx = FocusManager.instance.primaryFocus?.context;
            if (ctx != null &&
                (ctx.widget is EditableText ||
                    ctx.findAncestorWidgetOfExactType<EditableText>() !=
                        null)) {
              return KeyEventResult.ignored;
            }
            handled.add(event.logicalKey);
            return KeyEventResult.handled;
          },
          child: Scaffold(
            body: IndexedStack(
              index: 1,
              children: [
                Focus(autofocus: true, child: const SizedBox()),
                SingleChildScrollView(
                  child: GoogleTvAdbPanel(
                    host: '192.168.0.10',
                    wasConfigured: wasConfigured,
                    onConnected: () async {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(fieldKey));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit7);
    await tester.pump();
    expect(handled, isEmpty);
  }

  testWidgets(
    'digita nos campos do painel ADB sem acionar atalhos globais (pareamento e reconexão)',
    (tester) async {
      await verifyFieldTyping(
        tester,
        wasConfigured: false,
        fieldKey: const ValueKey('adb-pair-port'),
      );
      await verifyFieldTyping(
        tester,
        wasConfigured: true,
        fieldKey: const ValueKey('adb-conn-port'),
      );
    },
  );

  Future<void> pumpPanel(
    WidgetTester tester,
    Future<void> Function(String, int?, {int? pairingPort, String? code})
    configure, {
    bool wasConfigured = false,
    Future<void> Function()? onConnected,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: GoogleTvAdbPanel(
            host: '192.168.0.10',
            wasConfigured: wasConfigured,
            onConnected: onConnected ?? () async {},
            configure: configure,
          ),
        ),
      ),
    ),
  );

  final pairPort = find.byKey(const ValueKey('adb-pair-port'));
  final pairCode = find.byKey(const ValueKey('adb-pair-code'));
  final connPort = find.byKey(const ValueKey('adb-conn-port'));

  testWidgets(
    '1ª vez (wasConfigured: false): mostra código + porta da tela do código e distingue as duas portas',
    (tester) async {
      final calls = <String>[];
      await pumpPanel(tester, (host, port, {pairingPort, code}) async {
        calls.add('$port/$pairingPort/$code');
      });
      expect(pairCode, findsOneWidget);
      expect(pairPort, findsOneWidget);
      expect(connPort, findsNothing);
      expect(find.textContaining('Atenção às duas portas'), findsOneWidget);

      // Código sem a porta da tela do código: avisa e não tenta conectar.
      await tester.enterText(pairCode, '479888');
      await tester.tap(find.text('Conectar'));
      await tester.pump();
      expect(
        find.textContaining('Informe a porta da tela do código'),
        findsOneWidget,
      );
      expect(calls, isEmpty);
    },
  );

  testWidgets(
    'pareou sem achar a porta: etapa 2 pede só a porta de conexão e permite voltar ao pareamento',
    (tester) async {
      final calls = <String>[];
      var connected = 0;
      await pumpPanel(tester, (host, port, {pairingPort, code}) async {
        calls.add('$port/$pairingPort/$code');
        if (port == null) {
          throw const AdbConnectionPortException(
            paired: true,
            message: 'O SixF não achou a porta de conexão sozinho.',
          );
        }
      }, onConnected: () async => connected++);

      await tester.enterText(pairCode, '479888');
      await tester.enterText(pairPort, '37457');
      await tester.tap(find.text('Conectar'));
      await tester.pump();
      await tester.pump();

      expect(find.text('Pareado com a TV'), findsOneWidget);
      expect(pairPort, findsNothing);
      expect(pairCode, findsNothing);
      expect(connPort, findsOneWidget);
      expect(find.textContaining('não achou a porta'), findsOneWidget);
      expect(find.textContaining('agora a porta é outra'), findsOneWidget);
      expect(calls, ['null/37457/479888']);
      expect(connected, 0);

      // Pode voltar para parear novamente se precisar.
      await tester.tap(find.text('Parear de novo'));
      await tester.pump();
      expect(pairPort, findsOneWidget);
      expect(connPort, findsNothing);

      // Refaz o pareamento e conclui pela porta de conexão no formato IP:porta.
      await tester.enterText(pairCode, '479888');
      await tester.enterText(pairPort, '37457');
      await tester.tap(find.text('Conectar'));
      await tester.pump();
      await tester.pump();
      await tester.enterText(connPort, '192.168.15.2:37889');
      await tester.tap(find.text('Conectar'));
      await tester.pump();
      await tester.pump();
      expect(calls.last, '37889/null/null');
      expect(connected, 1);
    },
  );

  testWidgets(
    'reconexão rápida (wasConfigured: true): abre sem código, cai para porta de conexão e alterna para pareamento',
    (tester) async {
      final calls = <String>[];
      var connected = 0;
      await pumpPanel(
        tester,
        (host, port, {pairingPort, code}) async {
          calls.add('$port/$pairingPort/$code');
          if (port == null && pairingPort == null) {
            throw const AdbConnectionPortException(
              paired: false,
              message: 'O SixF não achou a porta de conexão sozinho.',
            );
          }
        },
        wasConfigured: true,
        onConnected: () async => connected++,
      );

      expect(find.text('Tentar de novo'), findsOneWidget);
      expect(find.text('Conectar pela porta'), findsOneWidget);
      expect(connPort, findsOneWidget);
      expect(pairPort, findsNothing);
      expect(pairCode, findsNothing);

      // Tentar de novo sem achar a porta via mDNS destaca a entrada da porta.
      await tester.tap(find.text('Tentar de novo'));
      await tester.pump();
      await tester.pump();
      expect(find.text('Falta a porta de conexão'), findsOneWidget);
      expect(find.text('Pareado com a TV'), findsNothing);
      expect(connPort, findsOneWidget);
      expect(find.text('Conectar'), findsOneWidget);

      // Alternar para pareamento com código e voltar para reconexão rápida.
      await tester.tap(find.text('Parear de novo com código'));
      await tester.pump();
      expect(pairPort, findsOneWidget);
      expect(pairCode, findsOneWidget);
      expect(connPort, findsNothing);

      await tester.tap(find.text('Voltar para reconexão rápida'));
      await tester.pump();
      expect(connPort, findsOneWidget);
      expect(pairPort, findsNothing);
      expect(find.text('Conectar pela porta'), findsOneWidget);

      // Conectar digitando IP:porta da tela principal.
      await tester.enterText(connPort, '192.168.15.2:37889');
      await tester.tap(find.text('Conectar pela porta'));
      await tester.pump();
      await tester.pump();
      expect(calls.last, '37889/null/null');
      expect(connected, 1);
    },
  );

  for (final size in const [
    Size(360, 760), // janela estreita no Windows
    Size(360, 640), // Android retrato compacto
    Size(740, 360), // Android paisagem
  ]) {
    testWidgets(
      'AppDrawerWidget aproveita toda a área sem overflow nem estado vazio no Chromecast sem ADB: $size',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'sixf_adb_port_192.168.15.2': 37889,
        });
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final driver = RecordingDriver(TvBrand.googleTv);
        final controller = RemoteController(initialDriver: driver);
        await controller.ready;
        addTearDown(controller.dispose);
        await controller.connect(
          ip: '192.168.15.2',
          brand: TvBrand.googleTv,
        );

        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: controller,
            child: const MaterialApp(home: Scaffold(body: AppDrawerWidget())),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(GoogleTvAdbPanel), findsOneWidget);
        expect(find.text('Nenhum aplicativo encontrado'), findsNothing);
        expect(find.text('Aplicativos do Chromecast'), findsOneWidget);

        if (size == const Size(360, 760)) {
          // O slot expandido abaixo do cabeçalho ocupa mais da metade da tela
          // (em vez de ficar preso ao teto de 40% como antes).
          final scrollFinder = find.ancestor(
            of: find.byType(GoogleTvAdbPanel),
            matching: find.byType(SingleChildScrollView),
          );
          final scrollSize = tester.getSize(scrollFinder.first);
          expect(scrollSize.height, greaterThan(size.height * 0.5));
        }
      },
    );
  }
}
