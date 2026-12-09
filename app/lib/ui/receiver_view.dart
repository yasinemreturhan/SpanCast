import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/airplay/airplay_service.dart';
import '../core/discovery/discovery_service.dart';
import '../core/protocol/models.dart';
import '../core/protocol/pairing_link.dart';
import '../core/server/signaling_server.dart';
import '../core/storage/trust_store.dart';
import '../core/utils/device_utils.dart';
import '../core/webrtc/webrtc_manager.dart';
import 'fullscreen_stream_view.dart';
import 'update_dialog.dart';
import 'widgets/app_theme.dart';

class ActiveStreamTile {
  final String senderId;
  final String name;
  final RTCVideoRenderer renderer;
  final WebRtcManager webrtc;
  bool isMuted = false;
  double volume = 1.8; // Default 1.8 (180% boost for clear and loud playback)

  ActiveStreamTile({required this.senderId, required this.name, required this.renderer, required this.webrtc});

  Future<void> setVolume(double newVolume) async {
    volume = newVolume.clamp(0.0, 3.0);
    final stream = renderer.srcObject;
    if (stream != null) {
      for (final t in stream.getAudioTracks()) {
        try {
          await Helper.setVolume(isMuted ? 0.0 : volume, t);
        } catch (_) {}
      }
    }
  }

  Future<void> toggleMute() async {
    isMuted = !isMuted;
    final stream = renderer.srcObject;
    if (stream != null) {
      for (final t in stream.getAudioTracks()) {
        t.enabled = !isMuted;
        try {
          await Helper.setVolume(isMuted ? 0.0 : volume, t);
        } catch (_) {}
      }
    }
  }

  Future<void> dispose() async {
    await webrtc.dispose();
    renderer.srcObject = null;
    await renderer.dispose();
  }
}

class ReceiverView extends StatefulWidget {
  /// TV layout: large type, remote (D-pad) navigation, no app bar above it.
  final bool tvMode;

  const ReceiverView({super.key, this.tvMode = false});

  @override
  State<ReceiverView> createState() => _ReceiverViewState();
}

class _ReceiverViewState extends State<ReceiverView> {
  SignalingServer? _server;
  WebSocket? _receiverSocket;
  String _pin = '------';
  List<String> _localIps = [];
  final Map<String, ActiveStreamTile> _tiles = {};
  final Map<String, String> _senderNames = {};

  late final DiscoveryService _discovery;
  TrustStore? _trustStore;

  bool _airPlayRunning = false;
  String? _airPlaySender;
  String _airPlayName = 'SpanCast TV';
  StreamSubscription? _airPlaySub;

  // Stream overlay (names, volume, fullscreen buttons) hides itself so the
  // picture stays clean; any key press, tap or mouse move brings it back.
  bool _overlayVisible = true;
  Timer? _overlayTimer;
  final FocusNode _streamFocus = FocusNode(debugLabel: 'stream');
  final FocusNode _overlayFocus = FocusNode(debugLabel: 'stream-controls');
  final FocusNode _firstActionFocus = FocusNode(debugLabel: 'first-action');
  DateTime? _lastBackPress;

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _discovery = DiscoveryService();
    _initReceiver();
  }

  Future<void> _initReceiver() async {
    _trustStore = await TrustStore.create();
    await _fetchLocalIps();

    if (_isAndroid) {
      _initAirPlay();
    }

    final name = DeviceUtils.deviceName;
    _server = SignalingServer(name: name, requestedPort: 8788);
    await _server!.start();

    // Broadcast availability on LAN so sender devices automatically discover this receiver
    final primaryIp = _localIps.isNotEmpty ? _localIps.first : 'localhost';
    _discovery.startBroadcasting(name: name, port: 8788, role: 'receiver', id: '$primaryIp:8788');

    // Connect local controller socket as receiver role
    try {
      final ws = await WebSocket.connect('ws://127.0.0.1:${_server!.port}/ws?role=receiver');
      _receiverSocket = ws;

      ws.listen(
        _handleReceiverMessage,
        onDone: () {
          if (mounted) setState(() => _tiles.clear());
        },
      );
    } catch (e) {
      debugPrint('Receiver WS error: $e');
    }
  }

  Future<void> _initAirPlay() async {
    final service = AirPlayService();
    _airPlaySub = service.statusStream.listen((status) {
      if (mounted) {
        setState(() {
          _airPlayRunning = status['isRunning'] as bool? ?? false;
          _airPlaySender = status['activeSender'] as String?;
          _airPlayName = status['deviceName'] as String? ?? 'SpanCast TV';
        });
      }
    });

    await service.startReceiver(name: 'SpanCast TV');
    await service.fetchStatus();
    if (mounted) {
      setState(() {
        _airPlayRunning = service.isRunning;
        _airPlaySender = service.activeSender;
        _airPlayName = service.deviceName;
      });
    }
  }

  Future<void> _toggleAirPlay(bool enable) async {
    final service = AirPlayService();
    if (enable) {
      await service.startReceiver(name: _airPlayName);
    } else {
      await service.stopReceiver();
    }
    if (mounted) {
      setState(() {
        _airPlayRunning = service.isRunning;
      });
    }
  }

  Future<void> _fetchLocalIps() async {
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      final ips = <String>[];
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          ips.add(addr.address);
        }
      }
      if (mounted) setState(() => _localIps = ips);
    } catch (_) {}
  }

  Future<void> _handleReceiverMessage(dynamic data) async {
    if (data is! String) return;
    final msg = SignalMessage.tryParse(data);
    if (msg == null) return;

    if (msg.type == 'pin') {
      if (mounted) setState(() => _pin = msg.pin ?? '------');
    } else if (msg.type == 'joined') {
      final senderId = msg.from;
      final senderName = msg.name ?? 'Cihaz';
      if (senderId != null) {
        _senderNames[senderId] = senderName;
        _trustStore?.addTrustedDevice(senderId, senderName);
      }
    } else if (msg.type == 'offer') {
      final senderId = msg.from;
      if (senderId == null) return;
      final payload = msg.payload as Map<String, dynamic>;

      // Create new tile for this sender
      final renderer = RTCVideoRenderer();
      await renderer.initialize();
      final webrtc = WebRtcManager();

      final tile = ActiveStreamTile(
        senderId: senderId,
        name: _senderNames[senderId] ?? 'Cihaz',
        renderer: renderer,
        webrtc: webrtc,
      );

      final answer = await webrtc.handleOffer(
        payload,
        (candidate) {
          _receiverSocket?.add(
            SignalMessage(
              type: 'ice',
              to: senderId,
              payload: {
                'candidate': candidate.candidate,
                'sdpMid': candidate.sdpMid,
                'sdpMLineIndex': candidate.sdpMLineIndex,
              },
            ).encode(),
          );
        },
        (stream) {
          if (renderer.srcObject != stream) {
            renderer.srcObject = stream;
          }
          for (final t in stream.getAudioTracks()) {
            t.enabled = true;
            try {
              Helper.setVolume(tile.volume, t);
            } catch (_) {}
          }
          if (Platform.isIOS || Platform.isAndroid) {
            try {
              Helper.setSpeakerphoneOn(true);
            } catch (_) {}
          }
          if (mounted) setState(() {});
        },
      );

      if (mounted) {
        setState(() {
          _tiles[senderId] = tile;
        });
        _showOverlay();
        _focusAfterFrame(_streamFocus);
      }

      _receiverSocket?.add(
        SignalMessage(type: 'answer', to: senderId, payload: {'sdp': answer.sdp, 'type': answer.type}).encode(),
      );
    } else if (msg.type == 'ice') {
      final senderId = msg.from;
      if (senderId != null && _tiles.containsKey(senderId)) {
        final payload = msg.payload as Map<String, dynamic>;
        await _tiles[senderId]?.webrtc.addCandidate(payload);
      }
    } else if (msg.type == 'left') {
      final senderId = msg.from;
      if (senderId != null && _tiles.containsKey(senderId)) {
        final tile = _tiles.remove(senderId);
        await tile?.dispose();
        if (mounted) setState(() {});
        if (_tiles.isEmpty && widget.tvMode) _focusAfterFrame(_firstActionFocus);
      }
    }
  }

  /// Moves remote focus after the next frame, once the target widget exists.
  void _focusAfterFrame(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && node.context != null) node.requestFocus();
    });
  }

  void _regeneratePin() {
    _receiverSocket?.add(const SignalMessage(type: 'regen').encode());
  }

  void _showTrustedDevicesDialog() {
    final trusted = _trustStore?.getTrustedDevices() ?? [];
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('Güvenilen Cihazlar', style: TextStyle(color: Colors.white)),
        content: SizedBox(
          width: 420,
          child: trusted.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text(
                    'Henüz kayıtlı cihaz yok. Bir kez kodla bağlanan cihaz bir dahaki sefere kod sormadan bağlanır.',
                    style: TextStyle(color: AppColors.textMuted),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: trusted.length,
                  separatorBuilder: (context, index) => const Divider(color: Colors.white12),
                  itemBuilder: (_, i) {
                    final item = trusted[i];
                    return ListTile(
                      leading: const Icon(Icons.verified_user, color: AppColors.accent),
                      title: Text(item['name'] ?? 'Cihaz', style: const TextStyle(color: Colors.white)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, color: AppColors.danger),
                        tooltip: 'Kaldır',
                        onPressed: () async {
                          await _trustStore?.revokeTrustedDevice(item['token'] ?? '');
                          if (!ctx.mounted) return;
                          Navigator.pop(ctx);
                          _showTrustedDevicesDialog();
                        },
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Kapat', style: TextStyle(color: AppColors.accent)),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Stream overlay handling
  // ---------------------------------------------------------------------------

  void _showOverlay() {
    _overlayTimer?.cancel();
    if (!_overlayVisible && mounted) setState(() => _overlayVisible = true);
    _overlayTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _overlayVisible = false);
      // Pull focus back from the (now hidden) buttons so the next key press
      // only reveals the overlay again.
      _streamFocus.requestFocus();
    });
  }

  KeyEventResult _onStreamKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.goBack || key == LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored; // handled by PopScope
    }
    if (!_overlayVisible) {
      _showOverlay();
      // First press only reveals the controls and puts the remote focus on them.
      _focusAfterFrame(_overlayFocus);
      return KeyEventResult.handled;
    }
    if (_streamFocus.hasPrimaryFocus) {
      // Controls are visible but nothing inside them is focused yet.
      _showOverlay();
      _overlayFocus.requestFocus();
      return KeyEventResult.handled;
    }
    _showOverlay();
    return KeyEventResult.ignored;
  }

  void _onBackWhileStreaming() {
    if (!_overlayVisible) {
      _showOverlay();
      return;
    }
    final now = DateTime.now();
    if (_lastBackPress != null && now.difference(_lastBackPress!) < const Duration(seconds: 2)) {
      SystemNavigator.pop();
      return;
    }
    _lastBackPress = now;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Yayını kapatıp çıkmak için Geri tuşuna tekrar basın'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  void dispose() {
    _overlayTimer?.cancel();
    _streamFocus.dispose();
    _overlayFocus.dispose();
    _firstActionFocus.dispose();
    _airPlaySub?.cancel();
    _discovery.dispose();
    _receiverSocket?.close();
    _server?.stop();
    for (final tile in _tiles.values) {
      tile.dispose();
    }
    _tiles.clear();
    DeviceUtils.setKeepScreenOn(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the TV awake (no screensaver) for as long as something is shown.
    DeviceUtils.setKeepScreenOn(_tiles.isNotEmpty);

    if (_tiles.isNotEmpty) return _buildStreaming();
    return _buildIdle();
  }

  // ---------------------------------------------------------------------------
  // Idle screen: "ready to receive"
  // ---------------------------------------------------------------------------

  Widget _buildIdle() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 820;
        final hPad = widget.tvMode ? 48.0 : (wide ? 32.0 : 16.0);

        final info = _buildPairingPanel(wide: wide);
        final help = _buildHelpPanel();
        final actions = _buildActions();

        final Widget body;
        if (wide) {
          body = Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.tvMode) ...[
                const Align(alignment: Alignment.centerLeft, child: AppLogo(size: 24)),
                const SizedBox(height: 16),
              ],
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 11, child: info),
                    const SizedBox(width: 24),
                    Expanded(flex: 9, child: help),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              actions,
            ],
          );
        } else {
          body = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [info, const SizedBox(height: 16), actions, const SizedBox(height: 16), help],
          );
        }

        return Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: hPad, vertical: widget.tvMode ? 24 : 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: wide ? 1100 : 560),
              child: body,
            ),
          ),
        );
      },
    );
  }

  Widget _buildPairingPanel({required bool wide}) {
    final ip = _localIps.isNotEmpty ? _localIps.first : null;
    return AppPanel(
      padding: EdgeInsets.all(wide ? 26 : 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(30),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.circle, color: AppColors.success, size: 10),
                SizedBox(width: 8),
                Text(
                  'Hazır · Bağlantı bekleniyor',
                  style: TextStyle(color: AppColors.success, fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Bu ekrana yansıtın',
            style: TextStyle(color: Colors.white, fontSize: wide ? 32 : 26, fontWeight: FontWeight.w800, height: 1.1),
          ),
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(
              style: const TextStyle(color: AppColors.textMuted, fontSize: 16),
              children: [
                const TextSpan(text: 'Ağda görünen ad: '),
                TextSpan(
                  text: DeviceUtils.deviceName,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'EŞLEŞME KODU',
            style: TextStyle(color: AppColors.textMuted, fontSize: 12, letterSpacing: 2.5, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          _PinDisplay(pin: _pin, large: wide),
          const SizedBox(height: 16),
          Row(
            children: [
              const Icon(Icons.wifi, color: AppColors.textMuted, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  ip != null ? 'Elle bağlanmak için adres: $ip:8788' : 'Ağ adresi alınıyor…',
                  style: const TextStyle(color: AppColors.textMuted, fontSize: 14),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQr() {
    final ip = _localIps.isNotEmpty ? _localIps.first : null;
    final ready = ip != null && RegExp(r'^\d{6}$').hasMatch(_pin);
    const size = 120.0;
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
      child: ready
          ? QrImageView(
              data: PairingLink(host: '$ip:8788', pin: _pin, name: DeviceUtils.deviceName).encode(),
              padding: EdgeInsets.zero,
              backgroundColor: Colors.white,
            )
          : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
    );
  }

  Widget _buildHelpPanel() {
    final name = DeviceUtils.deviceName;
    return AppPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Nasıl bağlanırım?',
            style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _buildQr(),
              const SizedBox(width: 18),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'En kolayı: QR okutun',
                      style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'Telefonda SpanCast\'i açıp "QR Okut"a dokunun. Kod yazmanıza gerek yok.',
                      style: TextStyle(color: Colors.white70, fontSize: 14, height: 1.35),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'Ya da listeden "$name" seçip 6 haneli kodu girin (aynı Wi-Fi).',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 13, height: 1.35),
          ),
          if (_isAndroid) ...[
            const SizedBox(height: 6),
            const Divider(color: Colors.white12),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(Icons.airplay, color: _airPlayRunning ? AppColors.accentAlt : AppColors.textMuted, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Mac / iPhone (AirPlay)',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        !_airPlayRunning
                            ? 'Kapalı'
                            : (_airPlaySender != null
                                  ? 'Yansıtılıyor: $_airPlaySender'
                                  : 'Ekran Yansıtma → "$_airPlayName"'),
                        style: TextStyle(
                          color: _airPlayRunning ? AppColors.textMuted : AppColors.warning,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildActions() {
    final s = widget.tvMode ? 1.1 : 1.0;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 14,
      runSpacing: 12,
      children: [
        TvButton(
          icon: Icons.refresh,
          label: 'Yeni Kod',
          onPressed: _regeneratePin,
          autofocus: widget.tvMode,
          focusNode: _firstActionFocus,
          scale: s,
        ),
        TvButton(
          icon: Icons.verified_user_outlined,
          label: 'Güvenilen Cihazlar',
          onPressed: _showTrustedDevicesDialog,
          scale: s,
        ),
        if (_isAndroid)
          TvButton(
            icon: _airPlayRunning ? Icons.airplay : Icons.airplay_outlined,
            label: _airPlayRunning ? 'AirPlay: Açık' : 'AirPlay: Kapalı',
            onPressed: () => _toggleAirPlay(!_airPlayRunning),
            scale: s,
          ),
        if (widget.tvMode)
          TvButton(
            icon: Icons.system_update_alt,
            label: 'Güncelle',
            onPressed: () => UpdateDialog.check(context, showIfLatest: true),
            scale: s,
          ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Streaming screen
  // ---------------------------------------------------------------------------

  Widget _buildStreaming() {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBackWhileStreaming();
      },
      child: Focus(
        focusNode: _streamFocus,
        autofocus: true,
        onKeyEvent: _onStreamKey,
        child: MouseRegion(
          onHover: (_) => _showOverlay(),
          child: Listener(
            onPointerDown: (_) => _showOverlay(),
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                children: [
                  Positioned.fill(child: _buildStreamGrid()),
                  Positioned(
                    top: 20,
                    left: 20,
                    child: _autoHide(
                      _Pill(
                        icon: Icons.circle,
                        iconColor: AppColors.success,
                        text: _tiles.length == 1
                            ? '${_tiles.values.first.name} yayında'
                            : '${_tiles.length} kaynak yayında',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _autoHide(Widget child) {
    return IgnorePointer(
      ignoring: !_overlayVisible,
      child: ExcludeFocus(
        excluding: !_overlayVisible,
        child: AnimatedOpacity(
          opacity: _overlayVisible ? 1 : 0,
          duration: const Duration(milliseconds: 250),
          child: child,
        ),
      ),
    );
  }

  Widget _buildStreamGrid() {
    final tileList = _tiles.values.toList();

    if (tileList.length == 1) {
      return _buildTile(tileList.first, single: true);
    }

    // 2 senders: split horizontally
    if (tileList.length == 2) {
      return Row(children: tileList.map((t) => Expanded(child: _buildTile(t, single: false))).toList());
    }

    // 3 or 4 senders: 2x2 grid
    return Column(
      children: [
        Expanded(
          child: Row(
            children: [
              Expanded(child: _buildTile(tileList[0], single: false)),
              Expanded(child: _buildTile(tileList[1], single: false)),
            ],
          ),
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(child: _buildTile(tileList[2], single: false)),
              if (tileList.length > 3) Expanded(child: _buildTile(tileList[3], single: false)) else const Spacer(),
            ],
          ),
        ),
      ],
    );
  }

  void _openFullscreen(ActiveStreamTile tile) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => FullscreenStreamView(
          tile: tile,
          onMuteChanged: () {
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }

  Widget _buildTile(ActiveStreamTile tile, {required bool single}) {
    final hasAudio = tile.renderer.srcObject?.getAudioTracks().isNotEmpty ?? false;

    return Container(
      margin: single ? EdgeInsets.zero : const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: single ? BorderRadius.zero : BorderRadius.circular(10),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          GestureDetector(
            onDoubleTap: () => _openFullscreen(tile),
            child: Center(
              child: RTCVideoView(tile.renderer, objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain),
            ),
          ),
          if (!single)
            Positioned(
              top: 12,
              left: 12,
              child: _autoHide(_Pill(icon: Icons.cast_connected, iconColor: AppColors.accent, text: tile.name)),
            ),
          Positioned(
            bottom: 20,
            right: 20,
            child: _autoHide(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasAudio) ...[
                    _OverlayIconButton(
                      icon: tile.isMuted ? Icons.volume_off : Icons.volume_up,
                      color: tile.isMuted ? AppColors.danger : Colors.white,
                      tooltip: tile.isMuted ? 'Sesi Aç' : 'Sesi Kapat',
                      onPressed: () async {
                        await tile.toggleMute();
                        if (mounted) setState(() {});
                        _showOverlay();
                      },
                    ),
                    const SizedBox(width: 10),
                  ],
                  _OverlayIconButton(
                    icon: Icons.fullscreen,
                    color: Colors.white,
                    tooltip: 'Tam Ekran',
                    focusNode: identical(tile, _tiles.values.first) ? _overlayFocus : null,
                    onPressed: () => _openFullscreen(tile),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Small widgets
// -----------------------------------------------------------------------------

class _PinDisplay extends StatelessWidget {
  final String pin;
  final bool large;
  const _PinDisplay({required this.pin, required this.large});

  @override
  Widget build(BuildContext context) {
    final digits = pin.split('');
    final box = large ? 62.0 : 46.0;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: large ? 10 : 6,
        children: [
          for (final d in digits)
            Container(
              width: box,
              height: box * 1.1,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.surfaceHigh,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
              ),
              child: Text(
                d,
                style: TextStyle(color: Colors.white, fontSize: large ? 38 : 28, fontWeight: FontWeight.w800),
              ),
            ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String text;
  const _Pill({required this.icon, required this.iconColor, required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(30)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: iconColor, size: 10),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

/// Round translucent button that shows a clear ring when focused with a remote.
class _OverlayIconButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onPressed;
  final FocusNode? focusNode;

  const _OverlayIconButton({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onPressed,
    this.focusNode,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon, color: color, size: 26),
      tooltip: tooltip,
      onPressed: onPressed,
      focusNode: focusNode,
      style: ButtonStyle(
        backgroundColor: WidgetStatePropertyAll(Colors.black.withValues(alpha: 0.6)),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(14)),
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? const BorderSide(color: AppColors.accent, width: 3)
              : BorderSide.none,
        ),
      ),
    );
  }
}
