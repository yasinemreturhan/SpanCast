// Dev-only Android check that the phone's own sound really reaches a
// receiver. Built only with --dart-define=SPANCAST_AUDIO_SELFTEST=true.
//
// Sender and receiver run in this one app and talk over a local WebRTC
// connection; a 440 Hz media tone is played and the receiver's inbound audio
// level is printed to logcat ("SELFTEST ...").
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../core/webrtc/webrtc_manager.dart';

class AudioSelfTestApp extends StatefulWidget {
  const AudioSelfTestApp({super.key});

  @override
  State<AudioSelfTestApp> createState() => _AudioSelfTestAppState();
}

class _AudioSelfTestAppState extends State<AudioSelfTestApp> {
  final List<String> _log = [];
  static const _channel = MethodChannel('app.doscreen/media_projection_service');

  void _say(String s) {
    debugPrint('SELFTEST $s');
    if (mounted) setState(() => _log.add(s));
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<double> _inboundEnergy(RTCPeerConnection pc) async {
    for (final r in await pc.getStats()) {
      if (r.type == 'inbound-rtp' && r.values['kind'] == 'audio') {
        return (r.values['totalAudioEnergy'] as num?)?.toDouble() ?? -1;
      }
    }
    return -2;
  }

  Future<void> _run() async {
    try {
      final sender = WebRtcManager();
      final receiver = WebRtcManager();
      _say('starting capture (accept the screen-share dialog)');
      await sender.startScreenCapture(enableAudio: true, enableSystemAudio: true, enableMicrophone: false);
      _say('capture started, waiting for ICE gathering');
      await Future.delayed(const Duration(seconds: 3));
      final offer = await sender.peerConnection!.getLocalDescription();
      final answer = await receiver.handleOffer(
        {'sdp': offer!.sdp, 'type': offer.type},
        (c) => sender.addCandidate({'candidate': c.candidate, 'sdpMid': c.sdpMid, 'sdpMLineIndex': c.sdpMLineIndex}),
        (stream) => _say('receiver got stream, audio tracks=${stream.getAudioTracks().length}'),
      );
      await sender.handleAnswer({'sdp': answer.sdp, 'type': answer.type});
      await Future.delayed(const Duration(seconds: 3));

      final before = await _inboundEnergy(receiver.peerConnection!);
      var diag = await _channel.invokeMapMethod<String, dynamic>('systemAudioDiagnostics', {'playTone': false});
      _say('before tone: receiverEnergy=$before diag=$diag');

      await _channel.invokeMapMethod<String, dynamic>('systemAudioDiagnostics', {'playTone': true});
      await Future.delayed(const Duration(milliseconds: 3500));
      final after = await _inboundEnergy(receiver.peerConnection!);
      diag = await _channel.invokeMapMethod<String, dynamic>('systemAudioDiagnostics', {'playTone': false});
      _say('after tone: receiverEnergy=$after diag=$diag');
      _say(after > before + 0.001 ? 'RESULT PASS (sound reached the receiver)' : 'RESULT FAIL');
      await sender.dispose();
      await receiver.dispose();
    } catch (e, st) {
      _say('ERROR $e\n$st');
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SafeArea(child: ListView(children: [for (final l in _log) Text(l)])),
      ),
    );
  }
}
