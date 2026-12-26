import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../controllers/remote_controller.dart';
import 'drivers/tv_driver.dart';

/// Ponte local entre o SixF e o plugin do Ulanzi Deck (somente Windows).
///
/// Escuta apenas em `127.0.0.1`, numa porta sorteada a cada abertura, e exige
/// a chave aleatória gravada com a porta em [fileName], na pasta de dados do
/// usuário. O pareamento com os aparelhos nunca sai do SixF: por aqui só
/// passam nomes de comandos de uma lista fechada e o estado para os ícones.
///
/// - `POST /v1/command` com `{"cmd": "<nome>"}` executa um comando.
/// - `GET /v1/events` mantém a conexão aberta e envia um JSON por linha a cada
///   mudança de estado.
class DeckBridgeService {
  DeckBridgeService(this._remote, {required this.directory});

  static const fileName = 'deck_bridge.json';
  static const _maxBody = 1024;
  static const _maxListeners = 8;

  final RemoteController _remote;
  final Directory directory;

  HttpServer? _server;
  String _token = '';
  String _lastState = '';
  Timer? _heartbeat;
  bool _togglingDevice = false;
  final Set<HttpResponse> _listeners = {};

  int? get port => _server?.port;
  File get _file => File('${directory.path}${Platform.pathSeparator}$fileName');

  Future<void> start() async {
    if (_server != null) return;
    final random = Random.secure();
    _token = base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onError: (Object e) => debugPrint('[DeckBridge] $e'),
    );
    await directory.create(recursive: true);
    await _file.writeAsString(
      jsonEncode({'port': server.port, 'token': _token}),
      flush: true,
    );
    _lastState = _encodeState();
    _remote.addListener(_publish);
    // Linha vazia periódica: descobre assinantes que caíram sem avisar.
    _heartbeat = Timer.periodic(const Duration(seconds: 15), (_) => _send(''));
  }

  Future<void> stop() async {
    final server = _server;
    if (server == null) return;
    _server = null;
    _remote.removeListener(_publish);
    _heartbeat?.cancel();
    _listeners.clear();
    await server.close(force: true);
    try {
      await _file.delete();
    } on FileSystemException {
      // Já removido, ou em uso: a chave gravada não vale mais.
    }
  }

  // --- HTTP ---

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      if (!_authorized(request)) {
        return await _reply(response, HttpStatus.forbidden, 'nao_autorizado');
      }
      if (request.method == 'GET' && request.uri.path == '/v1/events') {
        return await _subscribe(response);
      }
      if (request.method == 'POST' && request.uri.path == '/v1/command') {
        final command = await _readCommand(request);
        if (command == null) {
          return await _reply(response, HttpStatus.badRequest, 'invalido');
        }
        return await _reply(response, HttpStatus.ok, await _run(command));
      }
      await _reply(response, HttpStatus.notFound, 'invalido');
    } catch (e) {
      debugPrint('[DeckBridge] Falha ao atender: $e');
      try {
        await response.close();
      } catch (_) {}
    }
  }

  /// Páginas web enviam `Origin` e, em DNS rebinding, outro `Host`; o plugin
  /// não faz nenhum dos dois. A chave é exigida em todos os casos.
  bool _authorized(HttpRequest request) {
    if (request.headers.value('origin') != null) return false;
    if (request.headers.value(HttpHeaders.hostHeader) !=
        '127.0.0.1:${_server?.port}') {
      return false;
    }
    final given = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final expected = 'Bearer $_token';
    if (given.length != expected.length) return false;
    var difference = 0;
    for (var i = 0; i < expected.length; i++) {
      difference |= given.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }

  Future<String?> _readCommand(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) return null;
    }
    try {
      final body = jsonDecode(utf8.decode(bytes));
      final command = body is Map ? body['cmd'] : null;
      return command is String ? command : null;
    } on FormatException {
      return null;
    }
  }

  /// `result` é `ok` ou o motivo de o comando não ter sido enviado.
  Future<void> _reply(HttpResponse response, int status, String result) async {
    response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'result': result}));
    await response.close();
  }

  // --- Estado ---

  Future<void> _subscribe(HttpResponse response) async {
    if (_listeners.length >= _maxListeners) {
      return _reply(response, HttpStatus.serviceUnavailable, 'ocupado');
    }
    response
      ..bufferOutput = false
      ..headers.contentType = ContentType('application', 'x-ndjson')
      ..write('${_encodeState()}\n');
    _listeners.add(response);
    unawaited(
      response.done.then(
        (_) => _listeners.remove(response),
        onError: (_) => _listeners.remove(response),
      ),
    );
  }

  void _publish() {
    final state = _encodeState();
    if (state == _lastState) return;
    _lastState = state;
    _send(state);
  }

  void _send(String line) {
    for (final listener in _listeners.toList()) {
      try {
        listener.write('$line\n');
      } catch (_) {
        _listeners.remove(listener);
      }
    }
  }

  String _encodeState() {
    final session = _remote.volumeSession;
    final hasVolume =
        session != null && session.isConnected && session.volumeKnown;
    return jsonEncode({
      'chromecast': _remote.currentBrand == TvBrand.googleTv,
      'connected': _remote.isConnected,
      'connecting': _remote.isConnecting,
      'volumeChromecast': session?.device.brand == TvBrand.googleTv,
      'volume': hasVolume ? session.volumeLevel : null,
      'muted': hasVolume && session.isMuted,
    });
  }

  // --- Comandos ---

  late final Map<String, VoidCallback> _keys = {
    'up': _remote.dpadUp,
    'down': _remote.dpadDown,
    'left': _remote.dpadLeft,
    'right': _remote.dpadRight,
    'ok': _remote.dpadOk,
    'back': _remote.pressBack,
    'home': _remote.pressHome,
    'menu': _remote.pressMenu,
    'channel_up': _remote.channelUp,
    'channel_down': _remote.channelDown,
    'inputs': _remote.navInput,
    'rewind': _remote.mediaRewind,
    'forward': _remote.mediaFastForward,
    'youtube': () => _openApp('youtube', 'YouTube'),
    'netflix': () => _openApp('netflix', 'Netflix'),
  };

  late final Map<String, VoidCallback> _volumeKeys = {
    'volume_up': _remote.volumeUp,
    'volume_down': _remote.volumeDown,
    'mute': _remote.toggleMute,
  };

  Future<String> _run(String command) async {
    switch (command) {
      case 'toggle_device':
        return _toggleDevice();
      case 'power':
        return _power();
      case 'tv_digital' || 'hdmi1':
        if (!_remote.supportsDirectInputs) return 'indisponivel';
        return _whenConnected(
          command == 'hdmi1' ? _remote.switchHdmi1 : _remote.switchTvDigital,
        );
      case 'play_pause':
        if (_remote.currentBrand != TvBrand.googleTv) return 'indisponivel';
        return _whenConnected(_remote.mediaPlayPause);
    }
    final volume = _volumeKeys[command];
    if (volume != null) {
      return _whenConnected(volume, deviceId: _remote.volumeTargetId);
    }
    final key = _keys[command];
    return key == null ? 'invalido' : _whenConnected(key);
  }

  /// Sem conexão, o comando é descartado (chegaria fora de hora) e a conexão é
  /// retomada para o próximo toque.
  String _whenConnected(VoidCallback action, {String? deviceId}) {
    final id = deviceId ?? _remote.activeDeviceId;
    if (id == null) return 'sem_aparelho';
    if (!_remote.isDeviceConnected(id)) {
      unawaited(_remote.connectDevice(id));
      return 'conectando';
    }
    action();
    return 'ok';
  }

  Future<String> _toggleDevice() async {
    if (_togglingDevice) return 'conectando';
    if (_remote.toggleTarget == null) return 'sem_aparelho';
    _togglingDevice = true;
    try {
      return await _remote.toggleTvAndChromecast() ? 'ok' : 'sem_conexao';
    } finally {
      _togglingDevice = false;
    }
  }

  Future<String> _power() async {
    final id = _remote.activeDeviceId;
    if (id == null) return 'sem_aparelho';
    if (_remote.isConnected) {
      _remote.powerToggle();
      return 'ok';
    }
    if (_remote.isConnecting) return 'conectando';
    if (_remote.currentBrand == TvBrand.googleTv) {
      return _whenConnected(_remote.powerToggle);
    }
    if (_remote.wakeActiveTv()) return 'ok';
    // Sem MAC não há como ligar a TV, mas ela pode só estar desconectada.
    await _remote.connectDevice(id);
    return _remote.isConnected ? 'conectando' : 'sem_mac';
  }

  void _openApp(String key, String name) {
    // No Chromecast o atalho vai pelo canal de controle, sem depender do ADB.
    if (_remote.currentBrand != TvBrand.googleTv) {
      for (final app in _remote.installedApps) {
        if (app.iconAsset == 'assets/app_icons/$key.png') {
          _remote.openApp(app.id, appName: app.name);
          return;
        }
      }
      if (key == 'youtube') key = 'youtube.leanback.v4';
    }
    _remote.openApp(key, appName: name);
  }
}
