import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'dev/audio_selftest.dart';
import 'core/utils/device_utils.dart';
import 'ui/receiver_view.dart';
import 'ui/sender_view.dart';
import 'ui/update_dialog.dart';
import 'ui/widgets/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await WebRTC.initialize(options: {'zeroPlayoutDelay': true});
  } catch (_) {}
  await DeviceUtils.init();
  if (const bool.fromEnvironment('SPANCAST_AUDIO_SELFTEST')) {
    runApp(const AudioSelfTestApp());
    return;
  }
  runApp(const SpanCastApp());
}

class SpanCastApp extends StatelessWidget {
  const SpanCastApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SpanCast',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      // A TV can only receive, so it skips the tabs and opens the receiver directly.
      home: DeviceUtils.isTv ? const TvHomeScreen() : const HomeScreen(),
    );
  }
}

/// Android TV / Google TV: a single, remote-friendly receiver screen.
class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({super.key});

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen> with PeriodicUpdateCheck {
  @override
  void initState() {
    super.initState();
    startUpdateChecks();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: AppBackground(child: ReceiverView(tvMode: true)));
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with PeriodicUpdateCheck {
  int _index = 0;
  final Set<int> _visited = {0};

  @override
  void initState() {
    super.initState();
    startUpdateChecks();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AppBackground(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 6),
                child: Row(
                  children: [
                    const AppLogo(size: 20),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.system_update_alt, size: 20, color: AppColors.textMuted),
                      tooltip: 'Güncellemeleri Denetle',
                      onPressed: () => UpdateDialog.check(context, showIfLatest: true),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: SegmentedButton<int>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      backgroundColor: AppColors.surface,
                      selectedBackgroundColor: AppColors.accent,
                      selectedForegroundColor: AppColors.background,
                      foregroundColor: Colors.white70,
                      side: const BorderSide(color: AppColors.border),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    segments: const [
                      ButtonSegment(value: 0, icon: Icon(Icons.screen_share_outlined), label: Text('Ekranımı Paylaş')),
                      ButtonSegment(value: 1, icon: Icon(Icons.tv), label: Text('TV / Ekran Ol')),
                    ],
                    selected: {_index},
                    onSelectionChanged: (s) => setState(() {
                      _index = s.first;
                      _visited.add(_index);
                    }),
                  ),
                ),
              ),
              Expanded(
                // Views are created the first time they are opened (so a phone does
                // not advertise itself as a receiver until asked to) and then kept
                // alive, so a running stream survives switching between them.
                child: IndexedStack(
                  index: _index,
                  children: [
                    _visited.contains(0) ? const SenderView() : const SizedBox.shrink(),
                    _visited.contains(1) ? const ReceiverView() : const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
