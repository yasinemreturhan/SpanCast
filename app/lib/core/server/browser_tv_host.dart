import 'dart:io';

import '../utils/device_utils.dart';
import 'signaling_server.dart';

/// Lets a smart TV *without* SpanCast (Samsung, LG, ...) receive the screen
/// through its own web browser. The sending device runs the signaling server
/// and serves the receiver page at `http://<this-device>:<port>/tv`;
/// everything stays on the local network.
class BrowserTvHost {
  static const int defaultPort = 8788;

  SignalingServer? _server;
  int? _port;

  int? get port => _port;
  bool get isRunning => _port != null;

  /// Starts (or reuses) a server that serves /tv. Returns the port or null.
  Future<int?> start() async {
    if (_port != null) return _port;
    for (var p = defaultPort; p <= defaultPort + 3; p++) {
      final server = SignalingServer(name: DeviceUtils.deviceName, requestedPort: p);
      try {
        await server.start();
        _server = server;
        _port = p;
        return p;
      } on SocketException {
        // Port taken: fine if it is SpanCast's own receiver (same app or
        // another SpanCast on this device) that already serves /tv.
        if (await _servesTvPage(p)) {
          _port = p;
          return p;
        }
      }
    }
    return null;
  }

  Future<void> stop() async {
    await _server?.stop();
    _server = null;
    _port = null;
  }

  /// The addresses the TV can use, local-network ones first.
  static Future<List<String>> lanAddresses() async {
    final result = <String>[];
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
      for (final iface in interfaces) {
        for (final a in iface.addresses) {
          if (!a.isLinkLocal) result.add(a.address);
        }
      }
    } catch (_) {}
    result.sort((a, b) => _rank(a).compareTo(_rank(b)));
    return result;
  }

  static int _rank(String ip) {
    if (ip.startsWith('192.168.')) return 0;
    if (ip.startsWith('10.')) return 1;
    final parts = ip.split('.');
    if (parts.length == 4 && parts[0] == '172') {
      final second = int.tryParse(parts[1]) ?? 0;
      if (second >= 16 && second <= 31) return 2;
    }
    return 3; // VPN / other adapters last
  }

  static Future<bool> _servesTvPage(int port) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port/tv'));
      final res = await req.close();
      await res.drain<void>();
      return res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
