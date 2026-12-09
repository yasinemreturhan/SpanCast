import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/protocol/pairing_link.dart';
import 'widgets/app_theme.dart';

/// Camera page that scans the QR code shown on the TV and returns the
/// decoded [PairingLink] (or null when the user goes back).
class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  static Future<PairingLink?> open(BuildContext context) {
    return Navigator.of(context).push<PairingLink>(MaterialPageRoute(builder: (_) => const QrScanPage()));
  }

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );
  bool _done = false;
  bool _showWrongCode = false;

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final code in capture.barcodes) {
      final link = PairingLink.tryParse(code.rawValue);
      if (link != null) {
        _done = true;
        Navigator.of(context).pop(link);
        return;
      }
    }
    if (!_showWrongCode) setState(() => _showWrongCode = true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('TV\'deki QR kodu okutun'),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  error.errorCode == MobileScannerErrorCode.permissionDenied
                      ? 'Kamera izni verilmedi. Ayarlardan SpanCast için kamera iznini açın.'
                      : 'Kamera açılamadı.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70, fontSize: 16),
                ),
              ),
            ),
          ),
          // Viewfinder frame
          Center(
            child: Container(
              width: 250,
              height: 250,
              decoration: BoxDecoration(
                border: Border.all(color: AppColors.accent, width: 3),
                borderRadius: BorderRadius.circular(24),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Text(
                _showWrongCode
                    ? 'Bu bir SpanCast kodu değil. TV ekranındaki QR kodu okutun.'
                    : 'TV ekranındaki QR kodu çerçevenin içine alın.',
                textAlign: TextAlign.center,
                style: TextStyle(color: _showWrongCode ? AppColors.warning : Colors.white, fontSize: 15),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
