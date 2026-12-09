import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/utils/window_utils.dart';
import 'receiver_view.dart';
import 'widgets/app_theme.dart';

/// Full-screen view of one stream. The control bar at the bottom is made of
/// large round buttons so it works with a TV remote (left/right + OK) as well
/// as with a mouse or touch. It hides after a few seconds; any key, tap or
/// mouse move shows it again.
class FullscreenStreamView extends StatefulWidget {
  final ActiveStreamTile tile;
  final VoidCallback onMuteChanged;

  const FullscreenStreamView({super.key, required this.tile, required this.onMuteChanged});

  @override
  State<FullscreenStreamView> createState() => _FullscreenStreamViewState();
}

class _FullscreenStreamViewState extends State<FullscreenStreamView> {
  static const double _volumeStep = 0.25;
  static const double _maxVolume = 2.5;

  RTCVideoViewObjectFit _fitMode = RTCVideoViewObjectFit.RTCVideoViewObjectFitContain;
  bool _showControls = true;
  Timer? _hideTimer;
  final FocusNode _focusNode = FocusNode(debugLabel: 'fullscreen');
  final FocusNode _firstControl = FocusNode(debugLabel: 'fullscreen-first-control');

  ActiveStreamTile get _tile => widget.tile;
  bool get _hasAudio => _tile.renderer.srcObject?.getAudioTracks().isNotEmpty ?? false;

  @override
  void initState() {
    super.initState();
    WindowUtils.setFullScreen(true);
    _resetHideTimer();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _focusNode.dispose();
    _firstControl.dispose();
    WindowUtils.exitFullScreen();
    super.dispose();
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    if (!_showControls) {
      setState(() => _showControls = true);
    }
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!mounted) return;
      setState(() => _showControls = false);
      _focusNode.requestFocus();
    });
  }

  void _focusControlsAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _firstControl.context != null) _firstControl.requestFocus();
    });
  }

  void _toggleFitMode() {
    setState(() {
      _fitMode = (_fitMode == RTCVideoViewObjectFit.RTCVideoViewObjectFitContain)
          ? RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
          : RTCVideoViewObjectFit.RTCVideoViewObjectFitContain;
    });
    _resetHideTimer();
  }

  Future<void> _toggleMute() async {
    await _tile.toggleMute();
    widget.onMuteChanged();
    if (mounted) setState(() {});
    _resetHideTimer();
  }

  Future<void> _changeVolume(double delta) async {
    final next = ((_tile.volume + delta) / _volumeStep).round() * _volumeStep;
    await _tile.setVolume(next.clamp(0.0, _maxVolume));
    if (_tile.isMuted && _tile.volume > 0) {
      await _tile.toggleMute();
      widget.onMuteChanged();
    }
    if (mounted) setState(() {});
    _resetHideTimer();
  }

  void _exitFullscreen() {
    WindowUtils.exitFullScreen();
    Navigator.of(context).pop();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      _exitFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      _toggleFitMode();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.goBack) return KeyEventResult.ignored; // pops the route
    if (!_showControls || _focusNode.hasPrimaryFocus) {
      // TV remote: the first press only shows the controls and focuses them.
      _resetHideTimer();
      _focusControlsAfterFrame();
      return KeyEventResult.handled;
    }
    _resetHideTimer();
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final contain = _fitMode == RTCVideoViewObjectFit.RTCVideoViewObjectFitContain;
    final volumePct = (_tile.volume * 100).round();

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _onKey,
      child: MouseRegion(
        cursor: _showControls ? SystemMouseCursors.basic : SystemMouseCursors.none,
        onHover: (_) => _resetHideTimer(),
        child: GestureDetector(
          onTap: () {
            if (!_showControls) {
              _resetHideTimer();
            } else {
              setState(() => _showControls = false);
            }
          },
          onDoubleTap: _toggleFitMode,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                Center(child: RTCVideoView(_tile.renderer, objectFit: _fitMode)),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: IgnorePointer(
                    ignoring: !_showControls,
                    child: ExcludeFocus(
                      excluding: !_showControls,
                      child: AnimatedOpacity(
                        opacity: _showControls ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(24, 60, 24, 28),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [Color(0xCC000000), Colors.transparent],
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _tile.name,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 14,
                                  runSpacing: 12,
                                  children: [
                                    _RoundControl(
                                      icon: Icons.arrow_back,
                                      label: 'Geri',
                                      onPressed: _exitFullscreen,
                                      focusNode: _hasAudio ? null : _firstControl,
                                    ),
                                    if (_hasAudio) ...[
                                      _RoundControl(
                                        icon: _tile.isMuted ? Icons.volume_off : Icons.volume_up,
                                        label: _tile.isMuted ? 'Sesi Aç' : 'Sessiz',
                                        color: _tile.isMuted ? AppColors.danger : null,
                                        onPressed: _toggleMute,
                                        focusNode: _firstControl,
                                      ),
                                      _RoundControl(
                                        icon: Icons.remove,
                                        label: 'Ses −',
                                        onPressed: () => _changeVolume(-_volumeStep),
                                      ),
                                      _VolumeLabel(percent: _tile.isMuted ? 0 : volumePct),
                                      _RoundControl(
                                        icon: Icons.add,
                                        label: 'Ses +',
                                        onPressed: () => _changeVolume(_volumeStep),
                                      ),
                                    ],
                                    _RoundControl(
                                      icon: contain ? Icons.fit_screen : Icons.aspect_ratio,
                                      label: contain ? 'Sığdır' : 'Doldur',
                                      onPressed: _toggleFitMode,
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VolumeLabel extends StatelessWidget {
  final int percent;
  const _VolumeLabel({required this.percent});

  @override
  Widget build(BuildContext context) {
    final boosted = percent > 100;
    return SizedBox(
      width: 86,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '%$percent',
            style: TextStyle(
              color: boosted ? AppColors.warning : Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (percent / 250).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: Colors.white24,
              color: boosted ? AppColors.warning : AppColors.accent,
            ),
          ),
        ],
      ),
    );
  }
}

/// Big round button with a caption; shows a bright ring and grows when the
/// TV remote focus is on it.
class _RoundControl extends StatefulWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final FocusNode? focusNode;
  final Color? color;

  const _RoundControl({required this.icon, required this.label, required this.onPressed, this.focusNode, this.color});

  @override
  State<_RoundControl> createState() => _RoundControlState();
}

class _RoundControlState extends State<_RoundControl> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final fg = !enabled ? Colors.white30 : (_focused ? AppColors.background : (widget.color ?? Colors.white));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedScale(
          scale: _focused ? 1.12 : 1.0,
          duration: const Duration(milliseconds: 140),
          child: Material(
            color: Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              focusNode: widget.focusNode,
              onTap: widget.onPressed,
              onFocusChange: (f) => setState(() => _focused = f),
              focusColor: Colors.transparent,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _focused ? Colors.white : Colors.black.withValues(alpha: 0.55),
                  border: Border.all(color: _focused ? AppColors.accent : Colors.white24, width: _focused ? 3 : 1),
                ),
                child: Icon(widget.icon, color: fg, size: 28),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          widget.label,
          style: TextStyle(color: _focused ? Colors.white : Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
