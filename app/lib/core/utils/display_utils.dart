import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// How the computer screen is shown on the receiver.
enum ShareMode {
  /// The TV shows the same picture as the main monitor ("Ekranı Çoğalt").
  mirror,

  /// The TV becomes a separate, extended monitor ("2. Ekran").
  extend,
}

/// Which capture source to use for a [ShareMode].
class ShareTarget {
  /// Capture source id, or null for "the default (main) screen".
  final String? sourceId;

  /// Extend mode only: no second monitor exists yet (needs a virtual display).
  final bool needsSecondScreen;

  const ShareTarget(this.sourceId, {this.needsSecondScreen = false});
}

class DisplayUtils {
  static const MethodChannel _channel = MethodChannel('app.spancast/display');

  /// Id of the primary monitor as used by the screen capturer, when the
  /// platform can tell (Windows). Null when unknown.
  static Future<String?> primaryScreenId() async {
    if (kIsWeb || !Platform.isWindows) return null;
    try {
      final list = await _channel.invokeListMethod<Map>('screens') ?? const [];
      for (final s in list) {
        if (s['primary'] == true) return s['id']?.toString();
      }
    } catch (_) {}
    return null;
  }

  /// Picks the capture source for [mode].
  ///
  /// [screenIds] are the capture source ids in the capturer's order,
  /// [primaryId] the main monitor (if known) and [userChoice] a monitor the
  /// user picked by hand (always wins when it still exists).
  static ShareTarget resolve({
    required ShareMode mode,
    required List<String> screenIds,
    String? primaryId,
    String? userChoice,
  }) {
    if (userChoice != null && screenIds.contains(userChoice)) {
      return ShareTarget(userChoice);
    }
    final knownPrimary = primaryId != null && screenIds.contains(primaryId) ? primaryId : null;

    if (mode == ShareMode.mirror) {
      // Main monitor; without a known primary the capturer's default screen.
      return ShareTarget(knownPrimary);
    }

    // Extend: any monitor that is not the main one.
    final others = knownPrimary != null
        ? screenIds.where((id) => id != knownPrimary).toList()
        : (screenIds.length > 1 ? screenIds.sublist(1) : <String>[]);
    if (others.isEmpty) return const ShareTarget(null, needsSecondScreen: true);
    return ShareTarget(others.last);
  }

  /// Opens the system display settings (to switch on "extend").
  static Future<void> openDisplaySettings() async {
    try {
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', 'ms-settings:display']);
      } else if (Platform.isMacOS) {
        await Process.start('open', ['x-apple.systempreferences:com.apple.Displays-Settings.extension']);
      }
    } catch (_) {}
  }

  /// Whether this computer can mute its own speakers while sharing
  /// ("sound only on the TV"). Windows only for now.
  static bool get canMuteSpeakers => !kIsWeb && Platform.isWindows;

  /// Mutes (true) or restores (false) the PC speakers. The shared sound is
  /// captured per application, so the TV keeps getting it.
  static Future<bool> setSpeakersMuted(bool muted) async {
    if (!canMuteSpeakers) return false;
    try {
      return await _channel.invokeMethod<bool>('setSpeakersMuted', muted) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Where to get a free virtual monitor for "2. Ekran" mode.
  static String get virtualDisplayUrl => !kIsWeb && Platform.isMacOS
      ? 'https://github.com/waydabber/BetterDisplay/releases'
      : 'https://github.com/VirtualDrivers/Virtual-Display-Driver/releases';

  // ---------------------------------------------------------------------------
  // Windows: an extra, virtual monitor for "2. Ekran Yap"
  // ---------------------------------------------------------------------------

  /// Windows builds can add their own virtual monitor (bundled driver).
  static bool get supportsVirtualScreen => !kIsWeb && Platform.isWindows;

  static Future<VirtualScreenStatus> virtualScreenStatus() async {
    if (!supportsVirtualScreen) return const VirtualScreenStatus();
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('virtualScreenStatus') ?? const {};
      return VirtualScreenStatus(
        installed: m['installed'] == true,
        attached: m['attached'] == true,
        id: (m['id'] as String?)?.isNotEmpty == true ? m['id'] as String : null,
      );
    } catch (_) {
      return const VirtualScreenStatus();
    }
  }

  /// Adds the virtual monitor to the desktop (right of the others) and returns
  /// its capture source id, or null.
  static Future<String?> attachVirtualScreen({int width = 1920, int height = 1080}) async {
    try {
      final id = await _channel.invokeMethod<String>('attachVirtualScreen', {'width': width, 'height': height});
      return (id == null || id.isEmpty) ? null : id;
    } catch (_) {
      return null;
    }
  }

  static Future<void> detachVirtualScreen() async {
    if (!supportsVirtualScreen) return;
    try {
      await _channel.invokeMethod('detachVirtualScreen');
    } catch (_) {}
  }

  /// One-time install of the bundled Virtual Display Driver. Windows shows a
  /// single administrator prompt. Returns true when the driver is ready.
  static Future<bool> installVirtualScreen() async {
    if (!supportsVirtualScreen) return false;
    final sep = Platform.pathSeparator;
    final dir = '${File(Platform.resolvedExecutable).parent.path}${sep}vdd';
    final script = '$dir${sep}install-vdd.ps1';
    if (!File(script).existsSync()) return false;
    // Built as a script and passed with -EncodedCommand so paths with spaces
    // survive the two process hops (this app -> powershell -> elevated powershell).
    String quote(String s) => "'${s.replaceAll("'", "''")}'";
    final command =
        '\$s=${quote(script)}; \$d=${quote(dir)}; '
        'Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden '
        "-ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File \"{0}\" -Dir \"{1}\"' -f \$s,\$d)";
    try {
      await Process.run('powershell', ['-NoProfile', '-EncodedCommand', encodePowerShell(command)]);
    } catch (_) {
      return false;
    }
    // The device needs a moment to come up after the install.
    for (var i = 0; i < 20; i++) {
      final s = await virtualScreenStatus();
      if (s.installed) {
        // Windows switches a new monitor on right away; keep it off until a share starts.
        await detachVirtualScreen();
        return true;
      }
      await Future.delayed(const Duration(milliseconds: 750));
    }
    return false;
  }
}

/// PowerShell -EncodedCommand payload: base64 of the UTF-16LE script.
String encodePowerShell(String script) {
  final bytes = <int>[];
  for (final unit in script.codeUnits) {
    bytes
      ..add(unit & 0xff)
      ..add(unit >> 8);
  }
  return base64Encode(bytes);
}

class VirtualScreenStatus {
  final bool installed;
  final bool attached;
  final String? id;
  const VirtualScreenStatus({this.installed = false, this.attached = false, this.id});
}
