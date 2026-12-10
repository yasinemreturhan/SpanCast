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

  test('windows update script waits for the app, copies files and restarts', () {
    final script = UpdateService.buildWindowsUpdateScript(
      pid: 4242,
      sourceDir: r'C:\Temp\spancast_update\new',
      installDir: r'D:\Apps\SpanCast',
    );
    expect(script, contains(r"$src = 'C:\Temp\spancast_update\new'"));
    expect(script, contains(r"$dst = 'D:\Apps\SpanCast'"));
    expect(script, contains('Wait-Process -Id 4242 -Timeout 60'));
    // never a console tool (cmd/tasklist/find/robocopy hung when detached)
    expect(script, isNot(contains('tasklist')));
    expect(script, isNot(contains('robocopy')));
    // wait, then copy, then start the new exe
    expect(script.indexOf('Wait-Process'), lessThan(script.indexOf('Copy-Item')));
    expect(script.indexOf('Copy-Item'), lessThan(script.indexOf('SpanCast.exe')));
  });

  test('update script quotes paths with apostrophes', () {
    final script = UpdateService.buildWindowsUpdateScript(pid: 1, sourceDir: r"C:\O'Neil\new", installDir: r'C:\x');
    expect(script, contains(r"$src = 'C:\O''Neil\new'"));
  });
}
