import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AppUpdateInfo {
  final String version;
  final int versionCode;
  final String releaseDate;
  final String releaseNotes;
  final String downloadUrl;

  const AppUpdateInfo({
    required this.version,
    required this.versionCode,
    required this.releaseDate,
    required this.releaseNotes,
    required this.downloadUrl,
  });

  factory AppUpdateInfo.fromJson(Map<String, dynamic> json) {
    final downloads = json['downloads'] as Map<String, dynamic>? ?? {};
    String url = '';
    if (Platform.isAndroid) {
      url = downloads['android'] as String? ?? 'https://spancast.yasinemreturhan.com/SpanCast.apk';
    } else if (Platform.isWindows) {
      url = downloads['windows'] as String? ?? 'https://spancast.yasinemreturhan.com/SpanCast-Windows-x64.zip';
    } else if (Platform.isMacOS) {
      url = downloads['macos'] as String? ?? 'https://spancast.yasinemreturhan.com/SpanCast-macOS.zip';
    } else {
      url = 'https://spancast.yasinemreturhan.com';
    }

    return AppUpdateInfo(
      version: json['version'] as String? ?? '0.1.0',
      versionCode: json['versionCode'] as int? ?? 1,
      releaseDate: json['releaseDate'] as String? ?? '',
      releaseNotes: json['releaseNotes'] as String? ?? 'Performans ve kararlılık iyileştirmeleri.',
      downloadUrl: url,
    );
  }
}

class UpdateService {
  static const int currentVersionCode = 7;
  static const String currentVersionName = '0.2.5';

  /// Can be pointed at a local test server with
  /// --dart-define=SPANCAST_UPDATE_URL=http://127.0.0.1:8099/version.json
  static const String updateCheckUrl = String.fromEnvironment(
    'SPANCAST_UPDATE_URL',
    defaultValue: 'https://spancast.yasinemreturhan.com/version.json',
  );
  static const MethodChannel _channel = MethodChannel('app.spancast/updater');

  static String? _platformKey() {
    if (kIsWeb) return null;
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return null;
  }

  /// version.json may carry per-platform entries, e.g.
  /// `"platforms": {"macos": {"version": "0.1.0", "versionCode": 1}}`, so a
  /// platform whose build was not refreshed is not offered an "update" to the
  /// same old file. Fields of the matching entry override the top-level ones.
  @visibleForTesting
  static Map<String, dynamic> platformView(Map<String, dynamic> json, String? platform) {
    final platforms = json['platforms'];
    if (platform == null || platforms is! Map || platforms[platform] is! Map) return json;
    return {...json, ...Map<String, dynamic>.from(platforms[platform] as Map)};
  }

  /// Checks the remote server for any newer version of SpanCast.
  static Future<AppUpdateInfo?> checkForUpdate() async {
    try {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 6);
      final request = await client.getUrl(Uri.parse(updateCheckUrl));
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        final json = jsonDecode(body) as Map<String, dynamic>;
        final info = AppUpdateInfo.fromJson(platformView(json, _platformKey()));

        if (info.versionCode > currentVersionCode) {
          return info;
        }
      }
    } catch (e) {
      debugPrint('UpdateService check error: $e');
    }
    return null;
  }

  /// How an update is applied on this platform.
  static UpdateKind get updateKind {
    if (kIsWeb) return UpdateKind.openPage;
    if (Platform.isAndroid) return UpdateKind.installer;
    if (Platform.isWindows) return UpdateKind.selfReplace;
    return UpdateKind.openPage; // macOS / Linux: the download page opens
  }

  /// Downloads and applies the update:
  /// - Android: downloads the APK and opens the system installer (the user
  ///   confirms with one tap; side-loaded apps cannot update silently).
  /// - Windows: downloads the zip, extracts it, and a small script replaces
  ///   the app files after SpanCast exits, then starts the new version.
  /// - Others: opens the download link in the browser.
  static Future<void> downloadAndInstall({
    required String downloadUrl,
    required void Function(double progress, int received, int total) onProgress,
  }) async {
    if (updateKind == UpdateKind.openPage) {
      await openUrl(downloadUrl);
      return;
    }

    final isWindows = updateKind == UpdateKind.selfReplace;
    final workDir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}spancast_update');
    if (await workDir.exists()) await workDir.delete(recursive: true);
    await workDir.create(recursive: true);
    final targetFile = File('${workDir.path}${Platform.pathSeparator}${isWindows ? 'update.zip' : 'update.apk'}');

    await _download(downloadUrl, targetFile, onProgress);

    if (Platform.isAndroid) {
      final outcome = await _channel.invokeMethod<Object?>('installApk', {'filePath': targetFile.path});
      if (outcome == 'needs-permission') {
        _pendingApkPath = targetFile.path;
        throw const UpdateNeedsPermission();
      }
      return;
    }

    // Windows: make sure we can write next to the running exe; otherwise
    // (e.g. installed under Program Files) fall back to the download page.
    final installDir = File(Platform.resolvedExecutable).parent;
    try {
      final probe = File('${installDir.path}\\.spancast_write_test');
      await probe.writeAsString('ok');
      await probe.delete();
    } catch (_) {
      await openUrl(downloadUrl);
      return;
    }

    final extractDir = Directory('${workDir.path}\\new');
    final unzip = await Process.run('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-Command',
      "Expand-Archive -LiteralPath '${targetFile.path}' -DestinationPath '${extractDir.path}' -Force",
    ]);
    if (unzip.exitCode != 0 || !File('${extractDir.path}\\SpanCast.exe').existsSync()) {
      throw const UpdateException('Güncelleme paketi açılamadı.');
    }

    // The copy runs in a PowerShell script once SpanCast has exited.
    // Launch notes (measured on Windows 11): a *detached* powershell.exe does
    // not start at all, and a detached cmd script using tasklist | find hung
    // forever (v0.2.2-0.2.4). wscript runs PowerShell fully hidden; cmd is the
    // fallback if Windows Script Host is disabled.
    final script = File('${workDir.path}\\apply_update.ps1');
    await script.writeAsString(
      buildWindowsUpdateScript(pid: pid, sourceDir: extractDir.path, installDir: installDir.path),
    );
    final launcher = File('${workDir.path}\\run_hidden.vbs');
    await launcher.writeAsString(windowsHiddenLauncherVbs);
    try {
      await Process.start('wscript.exe', [launcher.path, script.path], mode: ProcessStartMode.detached);
    } catch (_) {
      await Process.start('cmd', [
        '/c',
        'powershell',
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        script.path,
      ], mode: ProcessStartMode.detached);
    }
    // Give the launcher a moment to start before this process disappears.
    await Future.delayed(const Duration(milliseconds: 800));
    exit(0);
  }

  /// Runs the PowerShell script given as its first argument with no window.
  static const String windowsHiddenLauncherVbs =
      'CreateObject("WScript.Shell").Run "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass '
      '-WindowStyle Hidden -File """ & WScript.Arguments(0) & """", 0, False\r\n';

  /// PowerShell script that waits (max 60 s) for the app to exit, copies the
  /// new files over the install folder and starts the updated app. Only
  /// in-process cmdlets are used, so no console window ever appears.
  @visibleForTesting
  static String buildWindowsUpdateScript({required int pid, required String sourceDir, required String installDir}) {
    String q(String s) => "'${s.replaceAll("'", "''")}'";
    return [
      r"$ErrorActionPreference = 'SilentlyContinue'",
      '\$src = ${q(sourceDir)}',
      '\$dst = ${q(installDir)}',
      'Wait-Process -Id $pid -Timeout 60',
      'Stop-Process -Id $pid -Force',
      'Start-Sleep -Milliseconds 500',
      r'for ($i = 0; $i -lt 10; $i++) {',
      r'  try { Copy-Item -Path (Join-Path $src "*") -Destination $dst -Recurse -Force -ErrorAction Stop; break }',
      r'  catch { Start-Sleep -Seconds 1 }',
      '}',
      r'Start-Process -FilePath (Join-Path $dst "SpanCast.exe") -WorkingDirectory $dst',
      '',
    ].join('\r\n');
  }

  static Future<void> _download(
    String url,
    File target,
    void Function(double progress, int received, int total) onProgress,
  ) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) {
        throw Exception('İndirme sunucu hatası: HTTP ${response.statusCode}');
      }
      final totalBytes = response.contentLength;
      final sink = target.openWrite();
      int receivedBytes = 0;
      await for (final chunk in response) {
        sink.add(chunk);
        receivedBytes += chunk.length;
        if (totalBytes > 0) onProgress(receivedBytes / totalBytes, receivedBytes, totalBytes);
      }
      await sink.flush();
      await sink.close();
    } finally {
      client.close();
    }
  }

  static String? _pendingApkPath;

  /// Retries the Android install after the user granted the permission.
  /// Returns true when the system installer was opened.
  static Future<bool> resumePendingInstall() async {
    final path = _pendingApkPath;
    if (path == null || !File(path).existsSync()) return false;
    final outcome = await _channel.invokeMethod<Object?>('installApk', {'filePath': path});
    if (outcome == 'started') {
      _pendingApkPath = null;
      return true;
    }
    return false;
  }

  /// Opens [url] in the default browser (desktop).
  static Future<void> openUrl(String url) async {
    try {
      if (Platform.isWindows) {
        await Process.start('rundll32', ['url.dll,FileProtocolHandler', url]);
      } else if (Platform.isMacOS) {
        await Process.start('open', [url]);
      } else if (Platform.isLinux) {
        await Process.start('xdg-open', [url]);
      }
    } catch (_) {}
  }
}

enum UpdateKind { installer, selfReplace, openPage }

/// An update problem with a message meant for the user.
class UpdateException implements Exception {
  final String message;
  const UpdateException(this.message);

  @override
  String toString() => message;
}

/// Android: the user has to allow "install unknown apps" once. The settings
/// page is already open; the install continues when SpanCast is back in front.
class UpdateNeedsPermission extends UpdateException {
  const UpdateNeedsPermission()
    : super('Açılan ayarda SpanCast için "Bu kaynaktan izin ver"i açıp geri dönün; kurulum kendiliğinden devam eder.');
}
