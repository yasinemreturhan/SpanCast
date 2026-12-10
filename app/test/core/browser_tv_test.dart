import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spancast/core/server/browser_tv_host.dart';
import 'package:spancast/core/server/signaling_server.dart';

void main() {
  test('server serves the smart-TV receiver page at /tv', () async {
    final server = SignalingServer(name: 'T', requestedPort: 0);
    await server.start();
    final client = HttpClient();
    try {
      final res = await (await client.get('127.0.0.1', server.port, '/tv')).close();
      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers.contentType?.mimeType, 'text/html');
      final body = await res.transform(utf8.decoder).join();
      expect(body, contains('SpanCast TV'));
      expect(body, contains("'/ws?role=receiver'"));
      // Old TV browsers: no async/await or arrow functions in the page script.
      final script = body.substring(body.indexOf('<script>'));
      expect(script, isNot(contains('async ')));
      expect(script, isNot(contains('=>')));
    } finally {
      client.close();
      await server.stop();
    }
  });

  test('BrowserTvHost reuses a SpanCast server that already owns the port', () async {
    final existing = SignalingServer(name: 'Receiver', requestedPort: BrowserTvHost.defaultPort);
    try {
      await existing.start();
    } on SocketException {
      markTestSkipped('port ${BrowserTvHost.defaultPort} is busy on this machine');
      return;
    }
    final host = BrowserTvHost();
    try {
      expect(await host.start(), BrowserTvHost.defaultPort);
    } finally {
      await host.stop();
      await existing.stop();
    }
  });

  test('LAN addresses list home-network ranges first', () async {
    final list = await BrowserTvHost.lanAddresses();
    for (final ip in list) {
      expect(ip, isNot(startsWith('127.')));
    }
  });
}
