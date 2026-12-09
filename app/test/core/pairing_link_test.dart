import 'package:flutter_test/flutter_test.dart';
import 'package:spancast/core/protocol/pairing_link.dart';

void main() {
  test('encode/parse round trip', () {
    const link = PairingLink(host: '192.168.1.20:8788', pin: '123456', name: 'Salon TV');
    final parsed = PairingLink.tryParse(link.encode());
    expect(parsed, isNotNull);
    expect(parsed!.host, '192.168.1.20:8788');
    expect(parsed.pin, '123456');
    expect(parsed.name, 'Salon TV');
  });

  test('rejects foreign or malformed data', () {
    expect(PairingLink.tryParse('https://example.com'), isNull);
    expect(PairingLink.tryParse('spancast://other?host=1.2.3.4'), isNull);
    expect(PairingLink.tryParse('spancast://connect?host=a b'), isNull);
    expect(PairingLink.tryParse('spancast://connect'), isNull);
    expect(PairingLink.tryParse(null), isNull);
  });

  test('drops an invalid pin but keeps the host', () {
    final parsed = PairingLink.tryParse('spancast://connect?host=10.0.0.5:8788&pin=12ab');
    expect(parsed!.host, '10.0.0.5:8788');
    expect(parsed.pin, isNull);
  });
}
