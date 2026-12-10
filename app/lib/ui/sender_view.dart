import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/client/signaling_client.dart';
import '../core/discovery/device_model.dart';
import '../core/discovery/discovery_service.dart';
import '../core/server/browser_tv_host.dart';
import '../core/protocol/pairing_link.dart';
import '../core/storage/trust_store.dart';
import '../core/update/update_service.dart';
import '../core/utils/device_utils.dart';
import '../core/utils/display_utils.dart';
import '../core/webrtc/webrtc_manager.dart';
import 'qr_scan_page.dart';
import 'widgets/app_theme.dart';

/// "Ekranımı Paylaş": pick a receiver, (on a computer) pick how the screen is
/// shown – the same picture ("Ekranı Çoğalt") or a separate monitor
/// ("2. Ekran") – and start. Everything else lives under "Gelişmiş ayarlar".
class SenderView extends StatefulWidget {
  const SenderView({super.key});

  @override
  State<SenderView> createState() => _SenderViewState();
}

class _SenderViewState extends State<SenderView> {
  final TextEditingController _hostController = TextEditingController();
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _nameController = TextEditingController(text: DeviceUtils.deviceName);

  SignalingClient? _client;
  WebRtcManager? _webrtc;
  bool _isStreaming = false;
  bool _isConnecting = false;
  bool _shareSystemAudio = true;
  bool _shareMicrophone = false;
  bool _isSystemAudioMuted = false;
  bool _isMicrophoneMuted = false;
  String? _statusMessage;
  bool _statusIsError = false;

  final DiscoveryService _discovery = DiscoveryService();
  StreamSubscription? _devicesSub;
  TrustStore? _trustStore;
  List<DiscoveredDevice> _discoveredDevices = [];
  String? _selectedDeviceToken;
  String? _selectedDeviceName;
  bool _showManualAddress = false;

  // Desktop capture
  ShareMode _mode = ShareMode.mirror;
  List<DesktopCapturerSource> _screens = [];
  String? _primaryScreenId;
  String? _userScreenChoice;
  bool _loadingScreens = false;
  VirtualScreenStatus? _virtualScreen;
  bool _virtualScreenAttached = false;
  bool _installingVirtualScreen = false;

  // Samsung / LG TV through its web browser (this device serves the page).
  final BrowserTvHost _browserTv = BrowserTvHost();
  bool _browserTvMode = false;
  List<String> _browserTvAddresses = [];

  int _targetFps = 30;

  /// Windows: mute the PC speakers while sharing, so the sound only plays on
  /// the TV ("Ses sadece TV'den").
  bool _soundOnlyOnTv = false;
  bool _speakersMutedNow = false;
  bool _hasMacScreenPermission = true;
  StreamSubscription<PairingLink>? _linkSub;

  bool get _isDesktop => WebRTC.platformIsDesktop;
  bool get _canScanQr => Platform.isAndroid || Platform.isIOS;

  /// Windows "2. Ekran Yap" uses SpanCast's own virtual monitor (a brand-new
  /// extra screen), not one of the monitors that are already there.
  bool get _usesVirtualScreen => _mode == ShareMode.extend && DisplayUtils.supportsVirtualScreen;

  ShareTarget get _target {
    if (_usesVirtualScreen) {
      // The source id is only known once the screen is added (at start).
      return ShareTarget(null, needsSecondScreen: !(_virtualScreen?.installed ?? false));
    }
    return DisplayUtils.resolve(
      mode: _mode,
      screenIds: _screens.map((s) => s.id).toList(),
      primaryId: _primaryScreenId,
      userChoice: _userScreenChoice,
    );
  }

  /// Adds the virtual monitor and waits until the screen capturer sees it.
  Future<String?> _attachVirtualScreen() async {
    final id = await DisplayUtils.attachVirtualScreen();
    if (id == null) return null;
    _virtualScreenAttached = true;
    for (var i = 0; i < 16; i++) {
      try {
        final sources = await desktopCapturer.getSources(types: [SourceType.Screen]);
        if (sources.any((s) => s.id == id)) return id;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 500));
    }
    return id; // let the capturer try anyway
  }

  Future<void> _detachVirtualScreen() async {
    if (!_virtualScreenAttached) return;
    _virtualScreenAttached = false;
    await DisplayUtils.detachVirtualScreen();
  }

  Future<void> _installVirtualScreen() async {
    setState(() {
      _installingVirtualScreen = true;
      _setStatus('Sanal ekran kuruluyor... Windows izin isterse "Evet" deyin.');
    });
    final ok = await DisplayUtils.installVirtualScreen();
    final status = await DisplayUtils.virtualScreenStatus();
    if (!mounted) return;
    setState(() {
      _installingVirtualScreen = false;
      _virtualScreen = status;
      _setStatus(
        ok
            ? 'Sanal ekran hazır. Yayını başlatınca TV yeni bir ekran olarak eklenecek.'
            : 'Sanal ekran kurulamadı (izin verilmedi ya da hata oluştu).',
        error: !ok,
      );
    });
  }

  @override
  void initState() {
    super.initState();
    _initDiscovery();
    _linkSub = DeviceUtils.pairingLinks.listen(_applyPairingLink);
    final pending = DeviceUtils.takePendingPairingLink();
    if (pending != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _applyPairingLink(pending);
      });
    }
    if (_isDesktop) _loadScreens();
    if (Platform.isMacOS) _checkMacScreenPermission();
  }

  // ---------------------------------------------------------------------------
  // Setup
  // ---------------------------------------------------------------------------

  Future<void> _checkMacScreenPermission() async {
    try {
      const platform = MethodChannel('app.doscreen/macos_permissions');
      final hasPerm = await platform.invokeMethod<bool>('hasScreenCapturePermission') ?? true;
      if (mounted) setState(() => _hasMacScreenPermission = hasPerm);
    } catch (_) {}
  }

  Future<void> _requestMacScreenPermission() async {
    try {
      const platform = MethodChannel('app.doscreen/macos_permissions');
      await platform.invokeMethod('requestScreenCapturePermission');
      await platform.invokeMethod('openScreenCaptureSettings');
      await Future.delayed(const Duration(seconds: 1));
      await _checkMacScreenPermission();
      await _loadScreens();
    } catch (_) {}
  }

  Future<void> _loadScreens() async {
    if (_loadingScreens) return;
    setState(() => _loadingScreens = true);
    try {
      final sources = await desktopCapturer.getSources(
        types: [SourceType.Screen],
        thumbnailSize: ThumbnailSize(320, 180),
      );
      final primary = await DisplayUtils.primaryScreenId();
      final virtualScreen = DisplayUtils.supportsVirtualScreen ? await DisplayUtils.virtualScreenStatus() : null;
      if (mounted) {
        setState(() {
          // The virtual monitor is SpanCast's own; never offer it as a normal screen.
          _screens = sources.where((s) => s.id != virtualScreen?.id).toList();
          _primaryScreenId = primary;
          _virtualScreen = virtualScreen;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingScreens = false);
    }
  }

  Future<void> _initDiscovery() async {
    _trustStore = await TrustStore.create();
    await _discovery.startListening();
    _devicesSub = _discovery.devicesStream.listen((devices) {
      if (mounted) setState(() => _discoveredDevices = devices.where((d) => d.role == 'receiver').toList());
    });
    if (mounted) setState(() {});
  }

  /// Fills in the receiver from a scanned QR code / opened link and starts
  /// sharing right away when a PIN (or a saved trust token) is available.
  void _applyPairingLink(PairingLink link) {
    if (_isStreaming || _isConnecting) return;
    setState(() {
      _hostController.text = link.host;
      if (link.pin != null) _pinController.text = link.pin!;
      _selectedDeviceToken = _trustStore?.getToken(link.host);
      _selectedDeviceName = link.name;
      _setStatus('${link.name ?? link.host} bulundu, bağlanılıyor...');
    });
    if (link.pin != null || _selectedDeviceToken != null) {
      _startSharing();
    }
  }

  Future<void> _scanQr() async {
    final link = await QrScanPage.open(context);
    if (link != null && mounted) _applyPairingLink(link);
  }

  /// Samsung / LG (no SpanCast app): this device serves the receiver page and
  /// the TV opens it in its own browser. Only the local network is used.
  Future<void> _selectBrowserTv() async {
    final port = await _browserTv.start();
    final addresses = await BrowserTvHost.lanAddresses();
    if (!mounted) return;
    setState(() {
      if (port == null) {
        _setStatus('TV sayfası başlatılamadı (8788-8791 portları dolu).', error: true);
        return;
      }
      _browserTvMode = true;
      _hostController.text = '127.0.0.1:$port';
      _selectedDeviceName = 'Samsung / LG TV';
      _selectedDeviceToken = null;
      _pinController.clear();
      _browserTvAddresses = addresses.map((ip) => '$ip:$port/tv').toList();
      _setStatus(null);
    });
  }

  Widget _buildBrowserTvSteps() {
    final main = _browserTvAddresses.isNotEmpty ? _browserTvAddresses.first : null;
    final others = _browserTvAddresses.skip(1).toList();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _NumberedLine(1, 'TV\'de internet tarayıcısını açın (Samsung: "Internet", LG: "Web Tarayıcı").'),
          const _NumberedLine(2, 'Adres çubuğuna şunu yazın:'),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 4, 0, 10),
            child: SelectableText(
              main ?? 'Ağ adresi bulunamadı. Wi-Fi\'a bağlı mısınız?',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.w800,
                fontFamily: 'monospace',
              ),
            ),
          ),
          const _NumberedLine(3, 'TV\'de çıkan 6 haneli kodu aşağıya yazıp yayını başlatın.'),
          const SizedBox(height: 4),
          Text(
            'Görüntü doğrudan bu cihazdan TV\'ye gider; internet kullanılmaz. '
            'TV ile bu cihaz aynı Wi-Fi\'da olmalı.'
            '${Platform.isWindows ? ' Windows güvenlik duvarı izin sorarsa "İzin ver" deyin.' : ''}',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.4),
          ),
          if (others.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'Açılmazsa şunları deneyin: ${others.join('  ·  ')}',
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }

  void _selectDevice(DiscoveredDevice device) {
    setState(() {
      _hostController.text = device.endpoint;
      _selectedDeviceName = device.name;
      _selectedDeviceToken = _trustStore?.getToken(device.endpoint);
      _browserTvMode = false;
      _statusMessage = null;
    });
  }

  void _setStatus(String? message, {bool error = false}) {
    _statusMessage = message;
    _statusIsError = error;
  }

  // ---------------------------------------------------------------------------
  // Sharing
  // ---------------------------------------------------------------------------

  Future<void> _startSharing() async {
    if (_isConnecting || _isStreaming) return;
    if (Platform.isMacOS) {
      await _checkMacScreenPermission();
      if (!_hasMacScreenPermission) {
        setState(() => _setStatus('Lütfen macOS Ekran Kaydı iznini verin.', error: true));
        await _requestMacScreenPermission();
        return;
      }
    }

    final host = _hostController.text.trim();
    final pin = _pinController.text.trim();
    final name = _nameController.text.trim().isEmpty ? DeviceUtils.deviceName : _nameController.text.trim();
    final token = _browserTvMode ? null : (_selectedDeviceToken ?? _trustStore?.getToken(host));

    if (host.isEmpty) {
      setState(() => _setStatus('Önce listeden bir TV / ekran seçin.', error: true));
      return;
    }
    if (token == null && !RegExp(r'^\d{6}$').hasMatch(pin)) {
      setState(() => _setStatus('TV ekranında yazan 6 haneli kodu girin.', error: true));
      return;
    }
    final target = _isDesktop ? _target : const ShareTarget(null);
    if (target.needsSecondScreen) {
      setState(() => _setStatus('2. ekran için önce sanal ekranı açın (aşağıdaki adımlar).', error: true));
      return;
    }

    setState(() {
      _isConnecting = true;
      _setStatus(token != null ? 'Kayıtlı cihaza bağlanılıyor...' : 'Bağlanılıyor...');
    });

    var cleanHost = host;
    if (!cleanHost.startsWith('http://') &&
        !cleanHost.startsWith('https://') &&
        !cleanHost.startsWith('ws://') &&
        !cleanHost.startsWith('wss://')) {
      cleanHost = 'http://$cleanHost';
    }
    var targetUri = Uri.parse(cleanHost);
    if (!targetUri.hasPort || targetUri.port == 80) {
      targetUri = targetUri.replace(port: 8788);
    }

    final client = SignalingClient(
      serverUri: targetUri,
      deviceName: name,
      pin: pin.isNotEmpty ? pin : '000000',
      trustToken: token,
    );
    _client = client;
    final webrtc = WebRtcManager(signalingClient: client);
    _webrtc = webrtc;

    client.on('_state', (msg) {
      if (mounted && !_isStreaming && msg.reason == 'authenticating') {
        setState(() => _setStatus('Doğrulanıyor...'));
      }
    });

    client.on('paired', (msg) async {
      final issued = client.issuedToken;
      if (issued != null) {
        // A browser TV page is a new room on every load: its token is useless.
        if (!_browserTvMode) await _trustStore?.saveToken(host, issued);
      }
      if (mounted) setState(() => _setStatus('Eşleşti! Ekran hazırlanıyor...'));
      try {
        var sourceId = target.sourceId;
        if (_usesVirtualScreen) {
          if (mounted) setState(() => _setStatus('Yeni ekran ekleniyor...'));
          sourceId = await _attachVirtualScreen();
          if (sourceId == null) {
            throw Exception('Sanal ekran eklenemedi');
          }
        }
        await webrtc.startScreenCapture(
          sourceId: sourceId,
          fps: _targetFps,
          enableAudio: _shareSystemAudio || _shareMicrophone,
          enableSystemAudio: _shareSystemAudio,
          enableMicrophone: _shareMicrophone,
        );
        if (mounted) {
          setState(() {
            _isStreaming = true;
            _isConnecting = false;
            _setStatus(null);
          });
        }
        if (_soundOnlyOnTv && _shareSystemAudio) {
          final ok = await DisplayUtils.setSpeakersMuted(true);
          if (mounted) setState(() => _speakersMutedNow = ok);
        }
      } catch (e) {
        if (mounted) setState(() => _setStatus('Ekran yakalanamadı: $e', error: true));
        _stopSharing();
      }
    });

    client.on('answer', (msg) async {
      await webrtc.handleAnswer(msg.payload as Map<String, dynamic>);
    });

    client.on('ice', (msg) async {
      await webrtc.addCandidate(msg.payload as Map<String, dynamic>);
    });

    client.on('error', (msg) async {
      final reason = msg.reason ?? 'Bilinmeyen hata';
      if (reason == 'bad-token') {
        await _trustStore?.removeToken(host);
        _selectedDeviceToken = null;
      }
      const errorMap = {
        'bad-pin': 'Kod hatalı. TV ekranındaki 6 haneli kodu kontrol edin.',
        'bad-token': 'Kayıt süresi doldu. Lütfen TV\'deki kodla tekrar bağlanın.',
        'room-full': 'Bu TV\'ye şu an en fazla 4 cihaz yansıtabilir.',
        'rate-limited': 'Çok fazla hatalı deneme. 1 dakika bekleyip tekrar deneyin.',
        'receiver-gone': 'TV bağlantıyı kapattı.',
        'connection-failed': 'TV\'ye ulaşılamadı. TV\'de SpanCast açık mı, iki cihaz aynı Wi-Fi\'da mı?',
      };
      if (mounted) setState(() => _setStatus(errorMap[reason] ?? reason, error: true));
      _stopSharing();
    });

    await client.connect();
  }

  void _stopSharing() {
    DisplayUtils.setSpeakersMuted(false); // no-op unless SpanCast muted them
    _detachVirtualScreen();
    _client?.close();
    _webrtc?.dispose();
    _client = null;
    _webrtc = null;
    if (mounted) {
      setState(() {
        _isStreaming = false;
        _isConnecting = false;
        _speakersMutedNow = false;
      });
    }
  }

  Future<void> _toggleSpeakersLive() async {
    final want = !_speakersMutedNow;
    final ok = await DisplayUtils.setSpeakersMuted(want);
    if (mounted) setState(() => _speakersMutedNow = want && ok);
  }

  @override
  void dispose() {
    _linkSub?.cancel();
    _devicesSub?.cancel();
    _discovery.dispose();
    _browserTv.stop();
    // Close the stream without setState (the element is being torn down).
    DisplayUtils.setSpeakersMuted(false);
    _detachVirtualScreen();
    _client?.close();
    _webrtc?.dispose();
    _hostController.dispose();
    _pinController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: _isStreaming ? _buildStreaming() : _buildSetup(),
        ),
      ),
    );
  }

  Widget _buildSetup() {
    final target = _isDesktop ? _target : const ShareTarget(null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (Platform.isMacOS && !_hasMacScreenPermission) ...[_buildMacPermissionWarning(), const SizedBox(height: 14)],
        _Section(
          step: 1,
          title: 'Hangi ekrana yansıtılsın?',
          trailing: _discoveredDevices.isEmpty ? const _Searching() : null,
          child: _buildDevicePicker(),
        ),
        if (_isDesktop) ...[
          const SizedBox(height: 14),
          _Section(step: 2, title: 'Nasıl görünsün?', child: _buildModePicker(target)),
        ],
        if (_statusMessage != null) ...[
          const SizedBox(height: 14),
          _StatusBanner(text: _statusMessage!, error: _statusIsError),
        ],
        const SizedBox(height: 16),
        _buildStartButton(target),
        const SizedBox(height: 12),
        _buildAdvanced(),
      ],
    );
  }

  // --- Step 1: receiver ------------------------------------------------------

  Widget _buildDevicePicker() {
    final host = _hostController.text.trim();
    final needsPin = host.isNotEmpty && _selectedDeviceToken == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_canScanQr) ...[
          FilledButton.icon(
            onPressed: _isConnecting ? null : _scanQr,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('TV\'deki QR Kodu Okut'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_discoveredDevices.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Text(
              'TV\'de SpanCast\'i açın; aynı Wi-Fi\'daki ekranlar burada kendiliğinden görünür.',
              style: TextStyle(color: AppColors.textMuted, fontSize: 13, height: 1.4),
            ),
          )
        else
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final dev in _discoveredDevices)
                _DeviceTile(
                  name: dev.name,
                  subtitle: _trustStore?.getToken(dev.endpoint) != null ? 'Kayıtlı · kod gerekmez' : dev.host,
                  selected: host == dev.endpoint,
                  trusted: _trustStore?.getToken(dev.endpoint) != null,
                  onTap: () => _selectDevice(dev),
                ),
            ],
          ),
        const SizedBox(height: 10),
        // Smart TVs without the app (Samsung, LG, ...): through the TV browser.
        _DeviceTile(
          name: 'Samsung / LG TV',
          subtitle: 'TV\'nin tarayıcısıyla · kurulum yok',
          icon: Icons.public,
          selected: _browserTvMode,
          trusted: false,
          onTap: _selectBrowserTv,
        ),
        if (_browserTvMode) ...[const SizedBox(height: 12), _buildBrowserTvSteps()],
        if (needsPin) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _pinController,
            keyboardType: TextInputType.number,
            maxLength: 6,
            textAlign: TextAlign.center,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            style: const TextStyle(color: Colors.white, letterSpacing: 10, fontSize: 24, fontWeight: FontWeight.w700),
            decoration: _inputDecoration(
              label: 'TV ekranındaki 6 haneli kod',
              icon: Icons.pin_outlined,
            ).copyWith(counterText: ''),
            onSubmitted: (_) => _startSharing(),
          ),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => setState(() => _showManualAddress = !_showManualAddress),
            icon: Icon(_showManualAddress ? Icons.expand_less : Icons.expand_more, size: 18),
            label: const Text('TV listede yok mu? Adresle bağlan'),
            style: TextButton.styleFrom(foregroundColor: AppColors.textMuted),
          ),
        ),
        if (_showManualAddress)
          TextField(
            controller: _hostController,
            style: const TextStyle(color: Colors.white),
            onChanged: (val) => setState(() {
              _selectedDeviceToken = _trustStore?.getToken(val.trim());
              _selectedDeviceName = null;
            }),
            decoration: _inputDecoration(
              label: 'TV adresi (TV ekranında yazar)',
              hint: '192.168.1.100:8788',
              icon: Icons.wifi,
            ),
          ),
      ],
    );
  }

  // --- Step 2: mirror / extend (desktop) --------------------------------------

  Widget _buildModePicker(ShareTarget target) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _ModeCard(
                  icon: Icons.content_copy_rounded,
                  title: 'Ekranı Çoğalt',
                  text: 'TV\'de bilgisayarınızın aynısı görünür.',
                  selected: _mode == ShareMode.mirror,
                  onTap: () => setState(() {
                    _mode = ShareMode.mirror;
                    _userScreenChoice = null;
                  }),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _ModeCard(
                  icon: Icons.add_to_queue_rounded,
                  title: '2. Ekran Yap',
                  text: DisplayUtils.supportsVirtualScreen
                      ? 'Bilgisayara yeni bir ekran eklenir; TV o ekran olur.'
                      : 'TV ayrı bir monitör olur, pencereleri TV\'ye sürüklersiniz.',
                  selected: _mode == ShareMode.extend,
                  onTap: () {
                    setState(() {
                      _mode = ShareMode.extend;
                      _userScreenChoice = null;
                    });
                    _loadScreens(); // a virtual screen may have just been added
                  },
                ),
              ),
            ],
          ),
        ),
        if (_usesVirtualScreen) ...[
          const SizedBox(height: 14),
          target.needsSecondScreen ? _buildVirtualScreenInstall() : _buildVirtualScreenReady(),
        ] else if (_mode == ShareMode.extend && target.needsSecondScreen) ...[
          const SizedBox(height: 14),
          _buildSecondScreenSetup(),
        ] else if (_screens.length > 1) ...[
          const SizedBox(height: 14),
          _buildScreenThumbnails(target),
        ],
        if (DisplayUtils.canMuteSpeakers) ...[
          const SizedBox(height: 10),
          SwitchListTile(
            value: _soundOnlyOnTv && _shareSystemAudio,
            onChanged: _shareSystemAudio ? (v) => setState(() => _soundOnlyOnTv = v) : null,
            title: const Text('Ses sadece TV\'den çıksın', style: TextStyle(color: Colors.white, fontSize: 14)),
            subtitle: const Text(
              'Paylaşım sürerken bilgisayarın hoparlörü susar, bitince geri açılır.',
              style: TextStyle(fontSize: 12),
            ),
            secondary: const Icon(Icons.speaker_group_outlined),
            contentPadding: EdgeInsets.zero,
          ),
        ],
      ],
    );
  }

  /// Windows, first use: install the bundled virtual screen driver.
  Widget _buildVirtualScreenInstall() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Bir kerelik kurulum',
            style: TextStyle(color: AppColors.accent, fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 6),
          const Text(
            'TV\'nin yeni bir ekran olarak eklenebilmesi için ücretsiz bir sanal ekran sürücüsü kurulur. '
            'Windows bir kez "Evet" diye izin ister; sonra her seferinde kendiliğinden çalışır.',
            style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _installingVirtualScreen ? null : _installVirtualScreen,
            icon: _installingVirtualScreen
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add_to_queue),
            label: Text(_installingVirtualScreen ? 'Kuruluyor...' : 'Sanal Ekranı Kur'),
          ),
        ],
      ),
    );
  }

  Widget _buildVirtualScreenReady() {
    return const Row(
      children: [
        Icon(Icons.check_circle, color: AppColors.success, size: 20),
        SizedBox(width: 8),
        Expanded(
          child: Text(
            'Yayın başlayınca bilgisayara yeni bir ekran eklenir ve TV\'de görünür. '
            'Pencereleri ekranın sağ kenarından TV\'ye sürükleyin. Yayın bitince ekran kaldırılır.',
            style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
          ),
        ),
      ],
    );
  }

  Widget _buildSecondScreenSetup() {
    final isMac = Platform.isMacOS;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Bilgisayarınızda tek ekran var',
            style: TextStyle(color: AppColors.warning, fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 6),
          Text(
            isMac
                ? 'TV\'yi 2. ekran yapmak için Mac\'te bir sanal ekran açılmalı (tek seferlik):'
                : 'TV\'yi 2. ekran yapmak için Windows\'ta bir sanal ekran açılmalı (tek seferlik):',
            style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 10),
          _NumberedLine(
            1,
            isMac
                ? 'Ücretsiz BetterDisplay\'i indirip açın, "Create Virtual Screen" deyin.'
                : 'Ücretsiz "Virtual Display Driver"ı indirip kurun.',
          ),
          _NumberedLine(
            2,
            isMac
                ? 'Ekran ayarlarında yeni ekranın "Genişlet" olarak durduğundan emin olun.'
                : 'Ekran ayarlarında "Bu ekranları genişlet"i seçin.',
          ),
          const _NumberedLine(3, 'Buraya dönüp "Ekranları Yenile"ye basın, sonra yayını başlatın.'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: () => UpdateService.openUrl(DisplayUtils.virtualDisplayUrl),
                icon: const Icon(Icons.download, size: 18),
                label: Text(isMac ? 'BetterDisplay İndir' : 'Sanal Ekranı İndir'),
              ),
              OutlinedButton.icon(
                onPressed: DisplayUtils.openDisplaySettings,
                icon: const Icon(Icons.settings_outlined, size: 18),
                label: const Text('Ekran Ayarları'),
              ),
              OutlinedButton.icon(
                onPressed: _loadingScreens ? null : _loadScreens,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Ekranları Yenile'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScreenThumbnails(ShareTarget target) {
    final selectedId = target.sourceId ?? _primaryScreenId ?? (_screens.isNotEmpty ? _screens.first.id : null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Paylaşılacak monitör',
                style: TextStyle(color: AppColors.textMuted, fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh, size: 18, color: AppColors.textMuted),
              tooltip: 'Ekranları Yenile',
              onPressed: _loadingScreens ? null : _loadScreens,
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (var i = 0; i < _screens.length; i++)
              _ScreenThumb(
                label: _screens[i].id == _primaryScreenId ? 'Ekran ${i + 1} · Ana' : 'Ekran ${i + 1}',
                image: _screens[i].thumbnail,
                selected: _screens[i].id == selectedId,
                onTap: () => setState(() => _userScreenChoice = _screens[i].id),
              ),
          ],
        ),
      ],
    );
  }

  // --- Start -----------------------------------------------------------------

  Widget _buildStartButton(ShareTarget target) {
    final String label;
    if (_isConnecting) {
      label = 'Bağlanılıyor...';
    } else if (!_isDesktop) {
      label = 'Yansıtmayı Başlat';
    } else if (_mode == ShareMode.extend) {
      label = '2. Ekran Olarak Başlat';
    } else {
      label = 'Ekranı Çoğalt ve Başlat';
    }
    final blocked = _isConnecting || (_isDesktop && target.needsSecondScreen);
    return FilledButton.icon(
      onPressed: blocked ? null : _startSharing,
      icon: _isConnecting
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.cast_rounded),
      label: Text(label),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 18),
        textStyle: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    );
  }

  // --- Advanced ---------------------------------------------------------------

  Widget _buildAdvanced() {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: Material(
        color: AppColors.surface.withValues(alpha: 0.6),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          leading: const Icon(Icons.tune, color: AppColors.textMuted),
          title: const Text('Gelişmiş ayarlar', style: TextStyle(color: Colors.white70, fontSize: 14)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDecoration(label: 'TV\'de görünecek adınız', icon: Icons.badge_outlined),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              value: _shareSystemAudio,
              onChanged: (v) => setState(() => _shareSystemAudio = v),
              title: const Text('Bilgisayar / telefon sesi', style: TextStyle(color: Colors.white, fontSize: 14)),
              subtitle: const Text('Video, müzik ve oyun sesleri TV\'den çıkar', style: TextStyle(fontSize: 12)),
              secondary: const Icon(Icons.volume_up_outlined),
              contentPadding: EdgeInsets.zero,
            ),
            SwitchListTile(
              value: _shareMicrophone,
              onChanged: (v) => setState(() => _shareMicrophone = v),
              title: const Text('Mikrofon', style: TextStyle(color: Colors.white, fontSize: 14)),
              subtitle: const Text('Konuşmanız TV\'den duyulur', style: TextStyle(fontSize: 12)),
              secondary: const Icon(Icons.mic_none),
              contentPadding: EdgeInsets.zero,
            ),
            const SizedBox(height: 8),
            const Text('Akıcılık', style: TextStyle(color: AppColors.textMuted, fontSize: 13)),
            const SizedBox(height: 6),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 30, label: Text('30 FPS · Film')),
                ButtonSegment(value: 60, label: Text('60 FPS · Oyun')),
              ],
              selected: {_targetFps},
              onSelectionChanged: (s) => setState(() => _targetFps = s.first),
            ),
            const SizedBox(height: 14),
            const _LatencyClock(),
          ],
        ),
      ),
    );
  }

  // --- Streaming ----------------------------------------------------------------

  Widget _buildStreaming() {
    final target = _selectedDeviceName ?? _hostController.text.trim();
    final modeText = !_isDesktop
        ? 'Ekranınız yansıtılıyor'
        : (_mode == ShareMode.extend ? 'TV 2. ekran olarak kullanılıyor' : 'Ekranınız çoğaltılıyor');
    return AppPanel(
      borderColor: AppColors.success.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Icon(Icons.cast_connected_rounded, color: AppColors.success, size: 56),
          const SizedBox(height: 12),
          Text(
            'Yayında: $target',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          Text(
            modeText,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textMuted, fontSize: 14),
          ),
          if (_isDesktop && _mode == ShareMode.extend) ...[
            const SizedBox(height: 6),
            const Text(
              'Pencereleri farenizle ekranın kenarından TV\'ye sürükleyin.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textMuted, fontSize: 13),
            ),
          ],
          const SizedBox(height: 22),
          Row(
            children: [
              if (_shareSystemAudio)
                Expanded(
                  child: _ToggleChip(
                    on: !_isSystemAudioMuted,
                    onIcon: Icons.volume_up,
                    offIcon: Icons.volume_off,
                    onText: 'Ses açık',
                    offText: 'Ses kapalı',
                    onTap: () {
                      setState(() => _isSystemAudioMuted = !_isSystemAudioMuted);
                      _webrtc?.setSystemAudioEnabled(!_isSystemAudioMuted);
                    },
                  ),
                ),
              if (_shareSystemAudio && _shareMicrophone) const SizedBox(width: 10),
              if (_shareMicrophone)
                Expanded(
                  child: _ToggleChip(
                    on: !_isMicrophoneMuted,
                    onIcon: Icons.mic,
                    offIcon: Icons.mic_off,
                    onText: 'Mikrofon açık',
                    offText: 'Mikrofon kapalı',
                    onTap: () {
                      setState(() => _isMicrophoneMuted = !_isMicrophoneMuted);
                      _webrtc?.setMicrophoneEnabled(!_isMicrophoneMuted);
                    },
                  ),
                ),
            ],
          ),
          if (DisplayUtils.canMuteSpeakers && _shareSystemAudio) ...[
            const SizedBox(height: 10),
            _ToggleChip(
              on: !_speakersMutedNow,
              onIcon: Icons.speaker,
              offIcon: Icons.tv,
              onText: 'Ses: bilgisayar + TV',
              offText: 'Ses: sadece TV',
              onTap: _toggleSpeakersLive,
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _stopSharing,
            icon: const Icon(Icons.stop_rounded),
            label: const Text('Yayını Durdur'),
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMacPermissionWarning() {
    return _StatusBanner(
      text: 'Mac ekranını paylaşmak için SpanCast\'e "Ekran Kaydı" izni verilmeli.',
      error: true,
      action: TextButton(onPressed: _requestMacScreenPermission, child: const Text('İzni Aç')),
    );
  }

  InputDecoration _inputDecoration({required String label, String? hint, IconData? icon}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: icon != null ? Icon(icon, color: AppColors.textMuted) : null,
      filled: true,
      fillColor: AppColors.background,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
    );
  }
}

// -----------------------------------------------------------------------------
// Small widgets
// -----------------------------------------------------------------------------

class _Section extends StatelessWidget {
  final int step;
  final String title;
  final Widget child;
  final Widget? trailing;

  const _Section({required this.step, required this.title, required this.child, this.trailing});

  @override
  Widget build(BuildContext context) {
    return AppPanel(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(colors: [AppColors.accent, AppColors.accentAlt]),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '$step',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _Searching extends StatelessWidget {
  const _Searching();

  @override
  Widget build(BuildContext context) {
    return const Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
        SizedBox(width: 6),
        Text('Aranıyor', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  final String name;
  final String subtitle;
  final bool selected;
  final bool trusted;
  final VoidCallback onTap;
  final IconData icon;

  const _DeviceTile({
    required this.name,
    required this.subtitle,
    required this.selected,
    required this.trusted,
    required this.onTap,
    this.icon = Icons.tv_rounded,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Ink(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent.withValues(alpha: 0.15) : AppColors.background,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? AppColors.accent : AppColors.border, width: selected ? 2 : 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: selected ? AppColors.accent : Colors.white70, size: 28),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                    if (trusted) ...[
                      const SizedBox(width: 6),
                      const Icon(Icons.verified, color: AppColors.success, size: 16),
                    ],
                  ],
                ),
                Text(subtitle, style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
              ],
            ),
            if (selected) ...[
              const SizedBox(width: 10),
              const Icon(Icons.check_circle, color: AppColors.accent, size: 20),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModeCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String text;
  final bool selected;
  final VoidCallback onTap;

  const _ModeCard({
    required this.icon,
    required this.title,
    required this.text,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Ink(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent.withValues(alpha: 0.12) : AppColors.background,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? AppColors.accent : AppColors.border, width: selected ? 2 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: selected ? AppColors.accent : Colors.white70, size: 26),
                const Spacer(),
                Icon(
                  selected ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: selected ? AppColors.accent : AppColors.textMuted,
                  size: 20,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              title,
              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(text, style: const TextStyle(color: AppColors.textMuted, fontSize: 12.5, height: 1.35)),
          ],
        ),
      ),
    );
  }
}

class _ScreenThumb extends StatelessWidget {
  final String label;
  final Uint8List? image;
  final bool selected;
  final VoidCallback onTap;

  const _ScreenThumb({required this.label, required this.image, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Ink(
        width: 170,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? AppColors.accent : AppColors.border, width: selected ? 2 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: image != null && image!.isNotEmpty
                    ? Image.memory(image!, fit: BoxFit.cover, gaplessPlayback: true)
                    : const ColoredBox(
                        color: AppColors.surfaceHigh,
                        child: Icon(Icons.desktop_windows_outlined, color: AppColors.textMuted),
                      ),
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(
                  selected ? Icons.check_circle : Icons.circle_outlined,
                  size: 16,
                  color: selected ? AppColors.accent : AppColors.textMuted,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12.5)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NumberedLine extends StatelessWidget {
  final int n;
  final String text;
  const _NumberedLine(this.n, this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$n.',
            style: const TextStyle(color: AppColors.warning, fontWeight: FontWeight.w800),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.35)),
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final String text;
  final bool error;
  final Widget? action;

  const _StatusBanner({required this.text, required this.error, this.action});

  @override
  Widget build(BuildContext context) {
    final color = error ? AppColors.warning : AppColors.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(error ? Icons.info_outline : Icons.sync, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 13.5),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

class _ToggleChip extends StatelessWidget {
  final bool on;
  final IconData onIcon;
  final IconData offIcon;
  final String onText;
  final String offText;
  final VoidCallback onTap;

  const _ToggleChip({
    required this.on,
    required this.onIcon,
    required this.offIcon,
    required this.onText,
    required this.offText,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = on ? AppColors.accent : AppColors.danger;
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(on ? onIcon : offIcon, color: color, size: 20),
      label: Text(on ? onText : offText, style: TextStyle(color: color)),
      style: OutlinedButton.styleFrom(
        side: BorderSide(color: color.withValues(alpha: 0.6)),
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    );
  }
}

/// Millisecond clock for measuring glass-to-glass latency (photo both screens).
/// Lives in its own widget so its 60 fps ticking does not rebuild the page.
class _LatencyClock extends StatefulWidget {
  const _LatencyClock();

  @override
  State<_LatencyClock> createState() => _LatencyClockState();
}

class _LatencyClockState extends State<_LatencyClock> {
  Timer? _timer;
  String _text = '';

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      setState(() {
        _text = '${two(now.hour)}:${two(now.minute)}:${two(now.second)}.${now.millisecond.toString().padLeft(3, '0')}';
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const Text(
          'Gecikme testi saati (iki ekranın fotoğrafını çekip karşılaştırın)',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.textMuted, fontSize: 11),
        ),
        const SizedBox(height: 4),
        Text(
          _text,
          style: const TextStyle(
            color: AppColors.warning,
            fontSize: 20,
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}
