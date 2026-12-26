import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sixf_remote/controllers/remote_controller.dart';
import 'package:sixf_remote/services/deck_bridge_service.dart';
import 'package:sixf_remote/services/drivers/google_tv_driver.dart';
import 'package:sixf_remote/services/drivers/lg_webos_driver.dart';
import 'package:sixf_remote/services/drivers/tv_driver.dart';
import 'package:sixf_remote/services/webos_service.dart';

class _FakeWebOs extends WebOsService {
  final List<String> sent = [];
  @override
  void sendCommand(String uri, [Map<String, dynamic>? params]) =>
      sent.add('$uri ${params ?? ''}'.trim());
  @override
  void sendButton(String name) => sent.add('button $name');
}

class _FakeLg extends LgWebOsDriver {
  _FakeLg() : super(webOsService: _FakeWebOs());
  bool reachable = true;
  DeviceConnectionState _state = DeviceConnectionState.disconnected;
  List<String> get sent => (webOsService as _FakeWebOs).sent;

  @override
  DeviceConnectionState get connectionState => _state;
  @override
  bool get isConnected => _state == DeviceConnectionState.connected;
  @override
  Future<bool> connect({
    required String ipAddress,
    String? authToken,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (!reachable) return false;
    _state = DeviceConnectionState.connected;
    onStateChanged?.call(_state);
    return true;
  }

  @override
  void disconnect() => _state = DeviceConnectionState.disconnected;
  @override
  Future<List<TvAppInfo>> getInstalledApps() async => [
    TvAppInfo.fromRaw(id: 'youtube.leanback.v4', name: 'YouTube'),
    TvAppInfo.fromRaw(id: 'netflix', name: 'Netflix'),
  ];
}

class _FakeCast extends GoogleTvDriver {
  final List<Object> sent = [];
  DeviceConnectionState _state = DeviceConnectionState.disconnected;

  @override
  DeviceConnectionState get connectionState => _state;
  @override
  bool get isConnected => _state == DeviceConnectionState.connected;
  @override
  Future<bool> connect({
    required String ipAddress,
    String? authToken,
    Duration timeout = const Duration(seconds: 4),
    bool pairAgain = false,
  }) async {
    _state = DeviceConnectionState.connected;
    onStateChanged?.call(_state);
    return true;
  }

  @override
  void disconnect() => _state = DeviceConnectionState.disconnected;
  @override
  void sendKey(RemoteKey key) => sent.add(key);
  @override
  void playPause() => sent.add('playPause');
  @override
  void setMute(bool mute) => sent.add('mudo $mute');
  @override
  void openApp(String appId) => sent.add('app $appId');
  @override
  Future<List<TvAppInfo>> getInstalledApps() async => [];
}

void main() {
  late _FakeLg lg;
  late _FakeCast cast;
  late RemoteController remote;
  late DeckBridgeService bridge;
  late Directory dir;
  late HttpClient client;
  late String token;

  Future<void> boot({bool withCast = true, String mac = ''}) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({
      'pref_saved_devices_v1': jsonEncode([
        SavedDevice(id: 'lg', name: 'TV', ip: '192.168.0.2', mac: mac).toJson(),
        if (withCast)
          const SavedDevice(
            id: 'cast',
            name: 'Chromecast',
            ip: '192.168.0.3',
            brand: TvBrand.googleTv,
          ).toJson(),
      ]),
      'pref_active_device_id': 'lg',
    });
    remote = RemoteController(
      driverFactory: (brand) =>
          brand == TvBrand.googleTv ? cast = _FakeCast() : lg = _FakeLg(),
      discoveryRunner: ({Duration? timeout, String? knownIp}) async => [],
    );
    await remote.ready;
    dir = await Directory.systemTemp.createTemp('deck_bridge_test');
    bridge = DeckBridgeService(remote, directory: dir);
    await bridge.start();
    final file = File('${dir.path}/${DeckBridgeService.fileName}');
    token = (jsonDecode(await file.readAsString()) as Map)['token'] as String;
    client = HttpClient();
  }

  tearDown(() async {
    client.close(force: true);
    await bridge.stop();
    remote.dispose();
    await dir.delete(recursive: true);
  });

  Future<(int, String)> post(
    String body, {
    Map<String, String> headers = const {},
    String? auth,
  }) async {
    final request = await client.post(
      '127.0.0.1',
      bridge.port!,
      '/v1/command',
    );
    request.headers.set('authorization', auth ?? 'Bearer $token');
    headers.forEach(request.headers.set);
    request.write(body);
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    return (
      response.statusCode,
      text.isEmpty ? '' : (jsonDecode(text) as Map)['result'] as String,
    );
  }

  Future<String> run(String cmd) async =>
      (await post(jsonEncode({'cmd': cmd}))).$2;

  test('recusa sem chave, chave errada, Origin e Host de outro site', () async {
    await boot();
    await remote.connectDevice('lg');
    lg.sent.clear();
    const body = '{"cmd":"up"}';
    expect((await post(body, auth: '')).$1, 403);
    expect((await post(body, auth: 'Bearer ${'x' * token.length}')).$1, 403);
    expect((await post(body, headers: {'origin': 'https://a.com'})).$1, 403);
    expect((await post(body, headers: {'host': 'a.com'})).$1, 403);
    expect(lg.sent, isEmpty);
    expect((await post(body)).$1, 200);
    expect(lg.sent, ['button UP']);
  });

  test('recusa corpo inválido, grande demais e comando desconhecido', () async {
    await boot();
    expect((await post('nada')).$1, 400);
    expect((await post('{"cmd":3}')).$1, 400);
    // Acima do limite a conexão é cortada sem ler o resto.
    await expectLater(post('{"cmd":"${'a' * 5000}"}'), throwsException);
    expect(await run('formatar'), 'invalido');
  });

  test('alterna entre TV e Chromecast sem mudar a imagem da TV',
      () async {
    await boot();
    await remote.connectDevice('lg');
    lg.sent.clear();

    expect(await run('toggle_device'), 'ok');
    expect(remote.activeDeviceId, 'cast');
    expect(cast.isConnected, isTrue);
    expect(lg.isConnected, isTrue);
    expect(lg.sent, isEmpty);

    expect(await run('toggle_device'), 'ok');
    expect(remote.activeDeviceId, 'lg');
    expect(lg.sent, isEmpty);
  });

  test('teclas seguem o aparelho ativo e o volume segue o alvo do app', () async {
    await boot();
    await remote.connectDevice('lg');
    await run('toggle_device');
    lg.sent.clear();

    for (final cmd in ['ok', 'play_pause', 'netflix', 'youtube', 'forward']) {
      expect(await run(cmd), 'ok', reason: cmd);
    }
    expect(cast.sent, [
      RemoteKey.dpadOk,
      'playPause',
      'app netflix',
      'app youtube',
      RemoteKey.fastForward,
    ]);
    expect(await run('tv_digital'), 'indisponivel');
    expect(lg.sent, isEmpty);

    // O volume do Chromecast costuma ser fixo: sem escolha, vale o da TV.
    expect(await run('volume_up'), 'ok');
    expect(await run('mute'), 'ok');
    expect(lg.sent, contains('ssap://audio/volumeUp'));
    expect(lg.sent.where((s) => s.contains('setMute')), hasLength(1));
    lg.sent.clear();

    await remote.setVolumeTarget('cast');
    cast.sent.clear();
    expect(await run('volume_down'), 'ok');
    expect(cast.sent, [RemoteKey.volumeDown]);
    expect(lg.sent, isEmpty);

    await run('toggle_device');
    lg.sent.clear();
    cast.sent.clear();
    expect(await run('volume_up'), 'ok');
    expect(lg.sent.first, 'ssap://audio/volumeUp');
    expect(cast.sent, isEmpty);
    lg.sent.clear();
    expect(await run('play_pause'), 'indisponivel');
    expect(await run('hdmi1'), 'ok');
    expect(lg.sent.first, contains('HDMI_1'));
    lg.sent.clear();
    expect(await run('menu'), 'ok');
    expect(lg.sent.single, contains('MENU'));
    lg.sent.clear();
    expect(await run('youtube'), 'ok');
    expect(lg.sent.single, contains('youtube.leanback.v4'));
  });

  test('sem conexão descarta o comando e reconecta', () async {
    await boot();
    expect(await run('up'), 'conectando');
    expect(lg.sent, isNot(contains('button UP')));
    await pumpEventQueue();
    expect(await run('up'), 'ok');
    expect(lg.sent, contains('button UP'));
  });

  test('ligar avisa quando a TV não tem MAC e desliga quando conectada',
      () async {
    await boot();
    lg.reachable = false;
    expect(await run('power'), 'sem_mac');
    lg.reachable = true;
    await remote.connectDevice('lg');
    lg.sent.clear();
    expect(await run('power'), 'ok');
    expect(lg.sent, contains('ssap://system/turnOff'));
  });

  test('sem Chromecast cadastrado a troca não faz nada', () async {
    await boot(withCast: false);
    expect(await run('toggle_device'), 'sem_aparelho');
    expect(remote.activeDeviceId, 'lg');
  });

  test('eventos enviam o estado inicial e as mudanças', () async {
    await boot();
    final request = await client.get('127.0.0.1', bridge.port!, '/v1/events');
    request.headers.set('authorization', 'Bearer $token');
    final response = await request.close();
    final states = StreamIterator(
      response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .where((line) => line.isNotEmpty)
          .map((line) => jsonDecode(line) as Map),
    );
    await states.moveNext();
    expect(states.current, containsPair('chromecast', false));
    expect(states.current, containsPair('volume', null));

    await remote.connectDevice('lg');
    lg.onVolumeStatusChanged?.call(23, true);
    while (states.current['volume'] != 23) {
      await states.moveNext().timeout(const Duration(seconds: 3));
    }
    expect(states.current, containsPair('muted', true));

    await run('toggle_device');
    while (states.current['chromecast'] != true) {
      await states.moveNext().timeout(const Duration(seconds: 3));
    }
    // O volume continua sendo o da TV, e o deck sabe disso.
    expect(states.current, containsPair('volumeChromecast', false));
    expect(states.current, containsPair('volume', 23));
    await remote.setVolumeTarget('cast');
    while (states.current['volumeChromecast'] != true) {
      await states.moveNext().timeout(const Duration(seconds: 3));
    }
    // Nunca mostra o número da TV como se fosse do Chromecast.
    expect(states.current, containsPair('volume', null));
    expect(states.current, containsPair('muted', false));
    cast.onVolumeStatusChanged?.call(40, false);
    while (states.current['volume'] != 40) {
      await states.moveNext().timeout(const Duration(seconds: 3));
    }
    await states.cancel();
  });

  test('ao parar, apaga o arquivo com a chave', () async {
    await boot();
    final file = File('${dir.path}/${DeckBridgeService.fileName}');
    expect(await file.exists(), isTrue);
    await bridge.stop();
    expect(await file.exists(), isFalse);
  });
}
