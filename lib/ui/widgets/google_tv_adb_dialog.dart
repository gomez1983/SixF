import 'package:flutter/material.dart';

import '../../services/google_tv_apps_adb.dart';
import '../theme/app_colors.dart';

/// Painel embutido na gaveta de Apps do Chromecast para (re)conectar o ADB.
///
/// Aparece somente quando a lista de aplicativos instalados não está
/// disponível. O controle remoto continua funcionando sem ele: só a lista de
/// apps depende da Depuração por Wi-Fi.
class GoogleTvAdbPanel extends StatefulWidget {
  const GoogleTvAdbPanel({
    super.key,
    required this.host,
    required this.wasConfigured,
    required this.onConnected,
    this.compact = false,
    this.configure = GoogleTvAppsAdb.configure,
  });

  final String host;

  /// Já houve pareamento nesta instalação (conexão caiu) ou é a 1ª vez.
  final bool wasConfigured;
  final Future<void> Function() onConnected;
  final bool compact;

  /// Pareamento/conexão ADB. Substituível nos testes de widget.
  final Future<void> Function(
    String host,
    int? port, {
    int? pairingPort,
    String? code,
  })
  configure;

  @override
  State<GoogleTvAdbPanel> createState() => _GoogleTvAdbPanelState();
}

class _GoogleTvAdbPanelState extends State<GoogleTvAdbPanel> {
  final _pairPort = TextEditingController();
  final _code = TextEditingController();
  final _connPort = TextEditingController();
  final _connPortFocus = FocusNode();
  bool _busy = false;

  /// Etapa 2: o pareamento está resolvido e só falta a porta de conexão.
  bool _needsConnectionPort = false;

  /// O pareamento por código foi concluído nesta tela (aviso de sucesso).
  bool _pairedNow = false;

  /// Usuário optou manualmente por refazer o pareamento com código.
  bool _forcePairing = false;
  String? _error;

  @override
  void didUpdateWidget(covariant GoogleTvAdbPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.host != widget.host) {
      _forcePairing = false;
      _needsConnectionPort = false;
      _pairedNow = false;
      _error = null;
      _pairPort.clear();
      _code.clear();
      _connPort.clear();
    }
  }

  @override
  void dispose() {
    _pairPort.dispose();
    _code.dispose();
    _connPort.dispose();
    _connPortFocus.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await widget.onConnected();
    } on AdbConnectionPortException catch (e) {
      if (!mounted) return;
      final inReconnect = widget.wasConfigured && !_forcePairing && !e.paired;
      setState(() {
        // No modo de reconexão ou se a porta digitada na etapa 2 falhou,
        // exibe o aviso; na primeira troca após parear, o título já explica.
        _error = (inReconnect || _needsConnectionPort) ? e.message : null;
        _pairedNow = _pairedNow || e.paired;
        _needsConnectionPort = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _connPortFocus.requestFocus();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString().replaceFirst('Bad state: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Etapa 1: pareia com a porta e o código da janela de pareamento.
  Future<void> _pair() => _run(() async {
    final pairPort = GoogleTvAppsAdb.parsePort(_pairPort.text);
    final code = _code.text.trim();
    if (pairPort == null) {
      throw StateError(
        'Informe a porta da tela do código (o número depois dos ":" na tela '
        '"Parear com o dispositivo").',
      );
    }
    if (code.length != 6) {
      throw StateError('Informe os 6 dígitos do código exibido na TV.');
    }
    await widget.configure(
      widget.host,
      null,
      pairingPort: pairPort,
      code: code,
    );
  });

  /// Etapa 2 / reconexão manual: TV já pareada, conecta na porta informada.
  Future<void> _connectPort() => _run(() async {
    final connPort = GoogleTvAppsAdb.parsePort(_connPort.text);
    if (connPort == null) {
      throw StateError(
        'Informe a porta exibida em "Endereço IP e porta" na tela '
        '"Depuração por Wi-Fi".',
      );
    }
    await widget.configure(widget.host, connPort);
  });

  /// Sem novo pareamento: só procura a porta atual (TV já autorizada).
  Future<void> _retry() => _run(() => widget.configure(widget.host, null));

  void _openPairing() => setState(() {
    _forcePairing = true;
    _needsConnectionPort = false;
    _pairedNow = false;
    _error = null;
  });

  void _backToReconnect() => setState(() {
    _forcePairing = false;
    _needsConnectionPort = false;
    _error = null;
  });

  void _backToPairing() => setState(() {
    _forcePairing = widget.wasConfigured;
    _needsConnectionPort = false;
    _pairedNow = false;
    _error = null;
    _connPort.clear();
  });

  @override
  Widget build(BuildContext context) {
    final highlight = AppColors.iconHighlightOf(context);
    final primary = AppColors.textPrimaryOf(context);
    final secondary = AppColors.textSecondaryOf(context);
    final borderSubtle = AppColors.borderSubtleOf(context);

    Widget step(int n, InlineSpan text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: highlight.withValues(alpha: 0.18),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$n',
              style: TextStyle(
                color: highlight,
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              text,
              style: TextStyle(color: primary, fontSize: 12.5, height: 1.35),
            ),
          ),
        ],
      ),
    );

    TextSpan b(String s) => TextSpan(
      text: s,
      style: const TextStyle(fontWeight: FontWeight.w700),
    );

    InputDecoration fieldDecoration(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      border: const OutlineInputBorder(),
    );

    Widget labeledField({required String label, required Widget child}) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: TextStyle(
                color: primary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 5),
            child,
          ],
        );

    Widget headerRow({
      required IconData icon,
      required Color iconColor,
      required String title,
      Key? titleKey,
    }) => Row(
      children: [
        Icon(icon, color: iconColor, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            key: titleKey,
            style: TextStyle(
              color: primary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );

    Widget callout(String text) => Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: highlight.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: highlight.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: highlight, size: 17),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: primary, fontSize: 12, height: 1.35),
            ),
          ),
        ],
      ),
    );

    final errorText = _error == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              style: const TextStyle(color: AppColors.powerRed, fontSize: 12),
            ),
          );

    Widget spinnerOr(IconData icon) => _busy
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(icon, size: 18);

    Widget connPortField() => labeledField(
      label: 'Porta da tela "Depuração por Wi-Fi"',
      child: TextField(
        key: const ValueKey('adb-conn-port'),
        controller: _connPort,
        focusNode: _connPortFocus,
        enabled: !_busy,
        keyboardType: TextInputType.number,
        decoration: fieldDecoration('ex.: 37889'),
        onSubmitted: (_) => _busy ? null : _connectPort(),
      ),
    );

    // Visão 1: Reconexão rápida (TV já pareada antes, sem precisar de código).
    List<Widget> buildReconnectView() => [
      headerRow(
        icon: Icons.link_off_rounded,
        iconColor: highlight,
        title: _needsConnectionPort
            ? 'Falta a porta de conexão'
            : 'Reconectar a lista de aplicativos',
        titleKey: _needsConnectionPort
            ? const ValueKey('adb-step-connection')
            : null,
      ),
      const SizedBox(height: 6),
      Text(
        _needsConnectionPort
            ? 'O SixF não achou a porta de conexão sozinho. Digite a porta abaixo:'
            : 'A Depuração por Wi-Fi foi desligada ou mudou de porta (o controle '
                  'continua funcionando). Se sixf@remote aparece em '
                  'Dispositivos pareados na TV, você não precisa de código:',
        style: TextStyle(color: secondary, fontSize: 12, height: 1.35),
      ),
      const SizedBox(height: 10),
      step(
        1,
        TextSpan(
          children: [
            const TextSpan(text: 'Na TV, abra '),
            b(
              'Configurações › Sistema › Opções do desenvolvedor › '
              'Depuração por Wi-Fi',
            ),
            const TextSpan(text: ' e marque '),
            b('Ativado'),
            const TextSpan(text: '.'),
          ],
        ),
      ),
      const SizedBox(height: 4),
      if (_needsConnectionPort)
        OutlinedButton.icon(
          onPressed: _busy ? null : _retry,
          icon: spinnerOr(Icons.refresh_rounded),
          label: const Text('Tentar de novo'),
        )
      else
        FilledButton.icon(
          onPressed: _busy ? null : _retry,
          icon: spinnerOr(Icons.refresh_rounded),
          label: const Text('Tentar de novo'),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Divider(height: 1, color: borderSubtle),
      ),
      Text.rich(
        TextSpan(
          children: [
            const TextSpan(text: 'Ou informe a porta manualmente: na tela '),
            b('Depuração por Wi-Fi'),
            const TextSpan(text: ' (onde aparece '),
            b('Ativado'),
            const TextSpan(text: '), olhe em '),
            b('Endereço IP e porta'),
            const TextSpan(text: ' e digite o número depois dos “:”.'),
          ],
        ),
        style: TextStyle(color: secondary, fontSize: 12, height: 1.35),
      ),
      const SizedBox(height: 8),
      connPortField(),
      ?errorText,
      const SizedBox(height: 10),
      if (_needsConnectionPort)
        FilledButton.icon(
          onPressed: _busy ? null : _connectPort,
          icon: spinnerOr(Icons.link_rounded),
          label: const Text('Conectar'),
        )
      else
        OutlinedButton.icon(
          onPressed: _busy ? null : _connectPort,
          icon: spinnerOr(Icons.link_rounded),
          label: const Text('Conectar pela porta'),
        ),
      const SizedBox(height: 8),
      TextButton(
        onPressed: _busy ? null : _openPairing,
        child: const Text('Parear de novo com código'),
      ),
      Text(
        'Use só se sixf@remote sumiu de Dispositivos pareados.',
        textAlign: TextAlign.center,
        style: TextStyle(color: secondary, fontSize: 11),
      ),
    ];

    // Visão 2: Etapa 2 pós-pareamento (pedindo apenas a porta de conexão).
    List<Widget> buildPostPairingConnectionView() => [
      headerRow(
        icon: Icons.check_circle_rounded,
        iconColor: AppColors.buttonGreen,
        title: 'Pareado com a TV',
        titleKey: const ValueKey('adb-step-connection'),
      ),
      const SizedBox(height: 6),
      Text(
        'Falta só um número: o SixF não achou a porta de conexão sozinho.',
        style: TextStyle(color: secondary, fontSize: 12, height: 1.35),
      ),
      const SizedBox(height: 10),
      step(
        1,
        TextSpan(
          children: [
            const TextSpan(text: 'Na TV, feche a tela do código para voltar à tela '),
            b('Depuração por Wi-Fi'),
            const TextSpan(text: ' (onde aparece '),
            b('Ativado'),
            const TextSpan(text: ').'),
          ],
        ),
      ),
      step(
        2,
        TextSpan(
          children: [
            b('Atenção: agora a porta é outra. '),
            const TextSpan(text: 'Em '),
            b('Endereço IP e porta'),
            const TextSpan(text: ' dessa tela, digite o número depois dos “:”.'),
          ],
        ),
      ),
      const SizedBox(height: 4),
      connPortField(),
      ?errorText,
      const SizedBox(height: 10),
      FilledButton.icon(
        onPressed: _busy ? null : _connectPort,
        icon: spinnerOr(Icons.link_rounded),
        label: const Text('Conectar'),
      ),
      const SizedBox(height: 4),
      TextButton(
        onPressed: _busy ? null : _backToPairing,
        child: const Text('Parear de novo'),
      ),
    ];

    // Visão 3: Pareamento com código de 6 dígitos (1ª vez ou forçado pelo usuário).
    List<Widget> buildPairingView() => [
      headerRow(
        icon: Icons.link_off_rounded,
        iconColor: highlight,
        title: widget.wasConfigured
            ? 'Parear novamente com a TV'
            : 'Mostrar os aplicativos do Chromecast',
      ),
      const SizedBox(height: 6),
      Text(
        widget.wasConfigured
            ? 'Gere um novo código se o pareamento foi removido da TV:'
            : 'Faça isto uma vez no Chromecast:',
        style: TextStyle(color: secondary, fontSize: 12, height: 1.35),
      ),
      const SizedBox(height: 10),
      step(
        1,
        TextSpan(
          children: [
            const TextSpan(text: 'Abra '),
            b(
              'Configurações › Sistema › Opções do desenvolvedor › '
              'Depuração por Wi-Fi',
            ),
            const TextSpan(text: ' e marque '),
            b('Ativado'),
            const TextSpan(text: '.'),
          ],
        ),
      ),
      step(
        2,
        TextSpan(
          children: [
            const TextSpan(text: 'Toque em '),
            b('Parear o dispositivo com um código de pareamento'),
            const TextSpan(
              text:
                  '. A TV abre a tela escura “Parear com o dispositivo” com '
                  'um código de 6 dígitos e um novo ',
            ),
            b('Endereço IP e porta'),
            const TextSpan(text: '.'),
          ],
        ),
      ),
      const SizedBox(height: 2),
      callout(
        'Atenção às duas portas: a TV mostra uma porta na tela '
        '“Depuração por Wi-Fi” e outra porta diferente na tela do código. '
        'Use aqui a porta da tela do código de 6 dígitos.',
      ),
      const SizedBox(height: 12),
      labeledField(
        label: 'Código de pareamento por Wi-Fi (6 dígitos)',
        child: TextField(
          key: const ValueKey('adb-pair-code'),
          controller: _code,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          maxLength: 6,
          decoration: fieldDecoration('ex.: 479888').copyWith(counterText: ''),
        ),
      ),
      const SizedBox(height: 10),
      labeledField(
        label: 'Porta da tela do código (número após “:”)',
        child: TextField(
          key: const ValueKey('adb-pair-port'),
          controller: _pairPort,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration: fieldDecoration('ex.: 37457'),
          onSubmitted: (_) => _busy ? null : _pair(),
        ),
      ),
      ?errorText,
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _busy ? null : _pair,
        icon: spinnerOr(Icons.link_rounded),
        label: const Text('Conectar'),
      ),
      if (widget.wasConfigured) ...[
        const SizedBox(height: 4),
        TextButton(
          onPressed: _busy ? null : _backToReconnect,
          child: const Text('Voltar para reconexão rápida'),
        ),
      ],
    ];

    final List<Widget> content;
    if (_pairedNow && _needsConnectionPort) {
      content = buildPostPairingConnectionView();
    } else if (widget.wasConfigured && !_forcePairing) {
      content = buildReconnectView();
    } else {
      content = buildPairingView();
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: highlight.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: highlight.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: content,
      ),
    );
  }
}
