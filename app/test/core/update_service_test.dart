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
      logPath: r'C:\Temp\spancast_update.log',
    );
    expect(script, contains(r"$src = 'C:\Temp\spancast_update\new'"));
    expect(script, contains(r"$dst = 'D:\Apps\SpanCast'"));
    expect(script, contains(r"$log = 'C:\Temp\spancast_update.log'"));
    expect(script, contains('Wait-Process -Id 4242 -Timeout 60'));
    // no pipe-based wait loop (it hung in a console-less process)
    expect(script, isNot(contains('tasklist')));
    expect(script, isNot(contains('find ')));
    expect(script, isNot(contains('timeout /t')));
    // single instance
    expect(script, contains(r"Mutex($false, 'Local\SpanCastUpdater')"));
    expect(script, contains('exit 2'));
    // robocopy exit code is checked (>= 8 is failure)
    expect(script, contains(r'$rc = $LASTEXITCODE'));
    expect(script, contains(r'if ($rc -lt 8) { break }'));
    // order: wait -> copy -> start
    expect(script.indexOf('Wait-Process'), lessThan(script.indexOf('robocopy')));
    expect(script.indexOf('robocopy'), lessThan(script.indexOf('Start-Process -FilePath')));
  });

  test('update script extracts the package itself before copying', () {
    final script = UpdateService.buildWindowsUpdateScript(
      pid: 7,
      zipPath: r'C:\T\update.zip',
      sourceDir: r'C:\T\new',
      installDir: r'C:\App',
      logPath: r'C:\T\u.log',
    );
    expect(script, contains(r"$zip = 'C:\T\update.zip'"));
    expect(script.indexOf('Expand-Archive'), lessThan(script.indexOf('robocopy')));
    expect(script, contains(r'$rc -ne 99'));
  });

  test('update script quotes paths with apostrophes', () {
    final script = UpdateService.buildWindowsUpdateScript(
      pid: 1,
      sourceDir: r"C:\O'Neil\new",
      installDir: r'C:\x',
      logPath: r'C:\l.log',
    );
    expect(script, contains(r"$src = 'C:\O''Neil\new'"));
  });
}
