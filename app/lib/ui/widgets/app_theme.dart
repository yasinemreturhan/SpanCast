import 'package:flutter/material.dart';

/// Shared colors and the app theme.
class AppColors {
  static const background = Color(0xFF0A0F1E);
  static const backgroundTop = Color(0xFF111A35);
  static const surface = Color(0xFF141B2E);
  static const surfaceHigh = Color(0xFF1C2540);
  static const border = Color(0x1FFFFFFF);
  static const accent = Color(0xFF22D3EE);
  static const accentAlt = Color(0xFF818CF8);
  static const success = Color(0xFF34D399);
  static const warning = Color(0xFFFBBF24);
  static const danger = Color(0xFFF87171);
  static const textMuted = Color(0xFF94A3B8);
}

ThemeData buildAppTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    scaffoldBackgroundColor: AppColors.background,
    colorScheme: const ColorScheme.dark(
      primary: AppColors.accent,
      secondary: AppColors.accentAlt,
      surface: AppColors.surface,
    ),
  );
  return base.copyWith(
    appBarTheme: const AppBarTheme(backgroundColor: Colors.transparent, elevation: 0, scrolledUnderElevation: 0),
    dialogTheme: const DialogThemeData(backgroundColor: AppColors.surface),
    focusColor: AppColors.accent.withValues(alpha: 0.25),
  );
}

/// Full-screen soft gradient background used by the home screens.
class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(-0.7, -0.9),
          radius: 1.6,
          colors: [AppColors.backgroundTop, AppColors.background],
        ),
      ),
      child: child,
    );
  }
}

/// Rounded glass-like panel.
class AppPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;

  const AppPanel({super.key, required this.child, this.padding = const EdgeInsets.all(24), this.borderColor});

  @override
  Widget build(BuildContext context) {
    // A Material (not a decorated Container) so ink splashes of buttons and
    // tiles inside the panel stay visible.
    return Material(
      color: AppColors.surface.withValues(alpha: 0.85),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: borderColor ?? AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    );
  }
}

/// SpanCast logo mark + wordmark.
class AppLogo extends StatelessWidget {
  final double size;
  const AppLogo({super.key, this.size = 22});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: EdgeInsets.all(size * 0.35),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [AppColors.accent, AppColors.accentAlt]),
            borderRadius: BorderRadius.circular(size * 0.5),
          ),
          child: Icon(Icons.cast_connected, color: Colors.white, size: size),
        ),
        SizedBox(width: size * 0.5),
        Text(
          'SpanCast',
          style: TextStyle(color: Colors.white, fontSize: size * 0.95, fontWeight: FontWeight.w800, letterSpacing: 0.3),
        ),
      ],
    );
  }
}

/// A button that is comfortable to use with a TV remote: clearly highlighted
/// and slightly enlarged when focused, and activated with OK / Enter.
class TvButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool primary;
  final bool autofocus;
  final FocusNode? focusNode;
  final double scale;

  const TvButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.autofocus = false,
    this.focusNode,
    this.scale = 1.0,
  });

  @override
  State<TvButton> createState() => _TvButtonState();
}

class _TvButtonState extends State<TvButton> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = _focused || _hovered;
    final s = widget.scale;
    final Color bg;
    final Color fg;
    if (_focused) {
      bg = Colors.white;
      fg = AppColors.background;
    } else if (widget.primary) {
      bg = AppColors.accent;
      fg = AppColors.background;
    } else {
      bg = active ? AppColors.surfaceHigh : AppColors.surfaceHigh.withValues(alpha: 0.7);
      fg = Colors.white;
    }

    return AnimatedScale(
      scale: _focused ? 1.06 : 1.0,
      duration: const Duration(milliseconds: 140),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: widget.focusNode,
          autofocus: widget.autofocus,
          onTap: widget.onPressed,
          onFocusChange: (f) => setState(() => _focused = f),
          onHover: (h) => setState(() => _hovered = h),
          borderRadius: BorderRadius.circular(16 * s),
          focusColor: Colors.transparent,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: EdgeInsets.symmetric(horizontal: 20 * s, vertical: 14 * s),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(16 * s),
              border: Border.all(color: _focused ? AppColors.accent : AppColors.border, width: _focused ? 3 : 1),
              boxShadow: _focused ? [BoxShadow(color: AppColors.accent.withValues(alpha: 0.45), blurRadius: 18)] : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon, color: fg, size: 20 * s),
                SizedBox(width: 10 * s),
                Text(
                  widget.label,
                  style: TextStyle(color: fg, fontSize: 15 * s, fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
