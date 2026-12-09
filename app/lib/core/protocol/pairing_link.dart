/// The data behind the QR code a receiver (TV) shows:
/// `spancast://connect?host=192.168.1.20:8788&pin=123456&name=Salon%20TV`.
///
/// Scanning it with the SpanCast app (or opening the link) fills in the
/// receiver address and PIN, so the user does not have to type anything.
class PairingLink {
  static const scheme = 'spancast';

  final String host;
  final String? pin;
  final String? name;

  const PairingLink({required this.host, this.pin, this.name});

  String encode() {
    final params = <String, String>{'host': host};
    if (pin != null && pin!.isNotEmpty) params['pin'] = pin!;
    if (name != null && name!.isNotEmpty) params['name'] = name!;
    return Uri(scheme: scheme, host: 'connect', queryParameters: params).toString();
  }

  /// Parses a scanned QR / opened link. Returns null when it is not a
  /// SpanCast pairing link or the data is invalid.
  static PairingLink? tryParse(String? raw) {
    if (raw == null) return null;
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != scheme || uri.host != 'connect') return null;

    final host = uri.queryParameters['host']?.trim() ?? '';
    if (!RegExp(r'^[A-Za-z0-9.\-]+(:\d{1,5})?$').hasMatch(host)) return null;

    var pin = uri.queryParameters['pin']?.trim();
    if (pin != null && !RegExp(r'^\d{6}$').hasMatch(pin)) pin = null;

    final name = uri.queryParameters['name']?.trim();
    return PairingLink(host: host, pin: pin, name: (name == null || name.isEmpty) ? null : name);
  }
}
