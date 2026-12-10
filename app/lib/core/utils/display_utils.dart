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
}
