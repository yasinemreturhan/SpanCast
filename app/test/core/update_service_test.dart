import 'package:flutter_test/flutter_test.dart';
import 'package:spancast/core/update/update_service.dart';

void main() {
  final json = <String, dynamic>{
    'version': '0.2.0',
    'versionCode': 2,
    'platforms': {
      'macos': {'version': '0.1.0', 'versionCode': 1},
    },
  };

  test('platform entry overrides the top-level version', () {
    final mac = UpdateService.platformView(json, 'macos');
    expect(mac['versionCode'], 1);
    expect(mac['version'], '0.1.0');
  });

  test('platforms without an entry use the top-level version', () {
    expect(UpdateService.platformView(json, 'android')['versionCode'], 2);
    expect(UpdateService.platformView(json, null)['versionCode'], 2);
    expect(UpdateService.platformView({'versionCode': 3}, 'windows')['versionCode'], 3);
  });
}
