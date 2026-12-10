import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../protocol/pairing_link.dart';

/// Native device helpers: TV detection, a friendly device name and
/// keeping the display awake while a stream is on screen.
class DeviceUtils {
  static const MethodChannel _channel = MethodChannel('app.spancast/device');

  static bool _isTv = false;
  static String _deviceName = '';

  /// True on Android TV / Google TV / Fire TV (leanback) devices.
  static bool get isTv => _isTv;

  /// Human readable name of this device, e.g. "Salon TV".
  static String get deviceName => _deviceName.isEmpty ? _fallbackName() : _deviceName;

  /// Reads the device info once at startup.
  static Future<void> init() async {
    if (kIsWeb) return;
    if (Platform.isAndroid) {
      try {
        _isTv = await _channel.invokeMethod<bool>('isTv') ?? false;
        _deviceName = await _channel.invokeMethod<String>('deviceName') ?? '';
        _pendingLink = PairingLink.tryParse(await _channel.invokeMethod<String>('initialLink'));
        _channel.setMethodCallHandler((call) async {
          if (call.method == 'onLink') {
            final link = PairingLink.tryParse(call.arguments as String?);
            if (link != null) _links.add(link);
          }
        });
      } catch (_) {}
    } else {
      try {
        _deviceName = Platform.localHostname;
      } catch (_) {}
    }
  }

  static PairingLink? _pendingLink;
  static final StreamController<PairingLink> _links = StreamController<PairingLink>.broadcast();

  /// `spancast://connect?...` links opened while the app is running.
  static Stream<PairingLink> get pairingLinks => _links.stream;

  /// The link the app was launched with (returned only once).
  static PairingLink? takePendingPairingLink() {
    final link = _pendingLink;
    _pendingLink = null;
    return link;
  }

  static bool _keepOn = false;

  /// True while a stream is shown full screen on this device.
  static bool get isKeepingScreenOn => _keepOn;

  /// Prevents the screensaver / sleep while [enable] is true. On Android this
  /// also wakes the screen if the TV screensaver is already showing.
  static Future<void> setKeepScreenOn(bool enable) async {
    if (_keepOn == enable) return;
    _keepOn = enable;
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setKeepScreenOn', {'enable': enable});
    } catch (_) {}
  }

  static String _fallbackName() {
    if (kIsWeb) return 'SpanCast';
    if (Platform.isAndroid) return _isTv ? 'SpanCast TV' : 'Android';
    if (Platform.isWindows) return 'Windows PC';
    if (Platform.isMacOS) return 'Mac';
    if (Platform.isLinux) return 'Linux PC';
    return 'SpanCast';
  }
}
