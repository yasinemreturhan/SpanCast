import 'package:flutter_test/flutter_test.dart';
import 'package:spancast/core/utils/display_utils.dart';

void main() {
  group('mirror', () {
    test('uses the primary monitor when it is known', () {
      final t = DisplayUtils.resolve(mode: ShareMode.mirror, screenIds: ['0', '1'], primaryId: '1');
      expect(t.sourceId, '1');
      expect(t.needsSecondScreen, isFalse);
    });

    test('falls back to the capturer default when primary is unknown', () {
      expect(DisplayUtils.resolve(mode: ShareMode.mirror, screenIds: ['0', '1']).sourceId, isNull);
      expect(DisplayUtils.resolve(mode: ShareMode.mirror, screenIds: ['0'], primaryId: '7').sourceId, isNull);
    });
  });

  group('extend', () {
    test('picks a monitor that is not the primary', () {
      final t = DisplayUtils.resolve(mode: ShareMode.extend, screenIds: ['0', '1'], primaryId: '0');
      expect(t.sourceId, '1');
    });

    test('primary in second place', () {
      final t = DisplayUtils.resolve(mode: ShareMode.extend, screenIds: ['0', '1'], primaryId: '1');
      expect(t.sourceId, '0');
    });

    test('unknown primary: skips the first screen', () {
      expect(DisplayUtils.resolve(mode: ShareMode.extend, screenIds: ['a', 'b']).sourceId, 'b');
    });

    test('a single monitor needs a virtual second screen', () {
      final t = DisplayUtils.resolve(mode: ShareMode.extend, screenIds: ['0'], primaryId: '0');
      expect(t.needsSecondScreen, isTrue);
      expect(DisplayUtils.resolve(mode: ShareMode.extend, screenIds: []).needsSecondScreen, isTrue);
    });
  });

  test('a monitor picked by hand always wins', () {
    final t = DisplayUtils.resolve(mode: ShareMode.mirror, screenIds: ['0', '1'], primaryId: '0', userChoice: '1');
    expect(t.sourceId, '1');
    final gone = DisplayUtils.resolve(mode: ShareMode.mirror, screenIds: ['0'], primaryId: '0', userChoice: '5');
    expect(gone.sourceId, '0');
  });

  test('PowerShell -EncodedCommand uses UTF-16LE base64', () {
    // Same as [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes('abc'))
    expect(encodePowerShell('abc'), 'YQBiAGMA');
    expect(encodePowerShell("\$s='C:\\a b'"), 'JABzAD0AJwBDADoAXABhACAAYgAnAA==');
  });
}
