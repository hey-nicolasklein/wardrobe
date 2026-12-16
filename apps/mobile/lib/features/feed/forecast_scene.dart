import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:form_mobile/app/form_tokens.dart';
import 'package:form_mobile/generated/locale_keys.g.dart';
import 'package:form_mobile/models/look_weather.dart';

enum Sky {
  clear(LocaleKeys.weatherClear, Color(0xFFFFEBBC)),
  partial(LocaleKeys.weatherPartial, Color(0xFFF9E6C6)),
  clouds(LocaleKeys.weatherClouds, Color(0xFFDCE6E6)),
  fog(LocaleKeys.weatherFog, Color(0xFFE0E5DD)),
  rain(LocaleKeys.weatherWet, Color(0xFFD3E4F0)),
  snow(LocaleKeys.weatherSnowy, Color(0xFFE2E5F7)),
  storm(LocaleKeys.weatherStorm, Color(0xFFD8D9EE)),
  free(LocaleKeys.weatherFree, Color(0xFFE3EBD7));

  const Sky(this.label, this.tint);
  final String label;
  final Color tint;

  static Sky forDay(ForecastDay day) => switch (day.code) {
    >= 95 => storm,
    _ when day.snowy => snow,
    _ when day.wet => rain,
    45 || 48 => fog,
    0 || 1 => clear,
    2 => partial,
    _ => clouds,
  };
}

/// A short loop on each new forecast. Only the artwork repaints while it plays.
class ForecastScene extends StatefulWidget {
  const ForecastScene(this.sky, {required this.selection, super.key});
  final Sky sky;
  final int selection;

  @override
  State<ForecastScene> createState() => _ForecastSceneState();
}

class _ForecastSceneState extends State<ForecastScene>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 5),
  );

  void _play() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _phase.value = 1;
    } else if (!_phase.isAnimating) {
      unawaited(_phase.forward(from: 0));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _play();
  }

  @override
  void didUpdateWidget(ForecastScene oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection) _play();
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _Landscape(widget.sky, _phase),
      size: const Size(140, 110),
    ),
  );
}

class _Landscape extends CustomPainter {
  _Landscape(this.sky, this.animation) : super(repaint: animation);
  final Sky sky;
  final Animation<double> animation;
  double get phase => animation.value;
  double get angle => phase * math.pi * 2;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 140, size.height / 110);
    final drift = math.sin(angle);
    final cold = sky == Sky.snow;
    final wet = sky == Sky.rain || sky == Sky.storm;
    final bright = sky == Sky.clear || sky == Sky.partial;
    if (sky == Sky.free) {
      _plane(canvas);
    } else {
      if (bright) _sun(canvas);
      if (sky == Sky.clear) {
        _cloud(canvas, 13 + 8 * drift, 48, 0.53, Colors.white70);
      } else {
        _cloud(canvas, 14 - 7 * drift, 33, 0.68, Colors.white60);
        _cloud(
          canvas,
          43 + 6 * drift,
          16 + 2 * math.sin(2 * angle),
          1,
          wet ? const Color(0xFF849EB8) : const Color(0xFFFDFCF8),
        );
      }
      if (cold || wet) _precipitation(canvas, cold);
      if (sky == Sky.fog) {
        for (var i = 0; i < 3; i++) {
          final start = Offset(23 + 15 * math.sin(angle + i), 54 + 8.0 * i);
          canvas.drawLine(
            start,
            start + const Offset(81, 0),
            Paint()
              ..color = Colors.white70
              ..strokeCap = StrokeCap.round
              ..strokeWidth = 4,
          );
        }
      }
    }

    // Overlapping cut-paper ridges and a little stand of firs.
    canvas
      ..drawPath(
        Path()
          ..moveTo(0, 110)
          ..cubicTo(32, 103, 55, 62, 95, 78)
          ..lineTo(140, 96)
          ..lineTo(140, 110)
          ..close(),
        Paint()
          ..color = cold
              ? Colors.white70
              : bright
              ? const Color(0xFFCDD39B)
              : const Color(0xFFAAC3BB),
      )
      ..drawPath(
        Path()
          ..moveTo(18, 110)
          ..cubicTo(75, 96, 95, 70, 140, 69)
          ..lineTo(140, 110)
          ..close(),
        Paint()
          ..color = cold ? const Color(0xFFC1D3E5) : const Color(0xFF7FA398),
      );
    final pine = Paint()..color = const Color(0xFF426960);
    for (final (x, y, h) in [
      (91.0, 96.0, 21.0),
      (108.0, 91.0, 38.0),
      (124.0, 93.0, 29.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y - h)
          ..lineTo(x + h * 0.24, y)
          ..lineTo(x - h * 0.24, y)
          ..close(),
        pine,
      );
    }
    canvas.drawPath(
      Path()
        ..moveTo(44, 110)
        ..quadraticBezierTo(89, 86, 140, 84)
        ..lineTo(140, 110)
        ..close(),
      pine,
    );
  }

  void _cloud(Canvas canvas, double x, double y, double scale, Color color) {
    canvas
      ..save()
      ..translate(x, y)
      ..scale(scale);
    final outline = Path()
      ..moveTo(14, 36)
      ..cubicTo(-5, 36, -4, 12, 14, 12)
      ..cubicTo(18, -5, 45, -4, 49, 12)
      ..cubicTo(64, 6, 78, 35, 57, 36)
      ..close();
    canvas
      ..drawPath(outline, Paint()..color = color)
      ..clipPath(outline)
      ..drawOval(
        const Rect.fromLTWH(1, -17, 63, 46),
        Paint()..color = Colors.white30,
      )
      ..restore();
  }

  void _sun(Canvas canvas) {
    canvas
      ..save()
      ..translate(85, 39 + 3 * math.sin(angle))
      ..rotate(angle / 10);
    final ray = Paint()
      ..color = const Color(0xFFF2A044)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.8;
    for (var i = 0; i < 10; i++) {
      canvas
        ..drawLine(const Offset(0, 24), const Offset(0, 30), ray)
        ..rotate(math.pi / 5);
    }
    canvas
      ..drawCircle(Offset.zero, 18, Paint()..color = const Color(0xFFFFB443))
      ..restore();
  }

  void _precipitation(Canvas canvas, bool snow) {
    final paint = Paint()
      ..color = snow ? Colors.white : const Color(0xFF467FA6)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 12; i++) {
      final progress = (phase * (snow ? 3 : 7) + i * .41) % 1;
      final x =
          56 +
          9 * (i % 6) +
          6 * math.sin(angle) +
          (snow ? 4 * math.sin(angle * 2 + i) : -11 * progress);
      final point = Offset(x, 54 + progress * 27);
      final scale = math.sin(progress * math.pi);
      if (snow) {
        canvas.drawCircle(point, 2.7 * scale, paint);
      } else {
        canvas.drawLine(point, point + Offset(-2.2 * scale, 5 * scale), paint);
      }
    }
    if (sky == Sky.storm) {
      canvas.drawPath(
        Path()
          ..moveTo(76, 41)
          ..lineTo(89, 41)
          ..lineTo(80, 54)
          ..lineTo(88, 54)
          ..lineTo(68, 76)
          ..lineTo(74, 59)
          ..lineTo(66, 59)
          ..close(),
        Paint()..color = const Color(0xFFFFD05B),
      );
    }
  }

  void _plane(Canvas canvas) {
    final trail =
        (Path()
              ..moveTo(5, 79)
              ..cubicTo(58, 85, 56, 22, 32, 49)
              ..cubicTo(15, 69, 55, 76, 80, 48))
            .computeMetrics()
            .first;
    final ink = Paint()
      ..color = FormTokens.green
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (var d = phase * 9; d < trail.length; d += 9) {
      canvas.drawPath(trail.extractPath(d, d + 5), ink);
    }
    canvas
      ..save()
      ..translate(4 * math.sin(angle), 4 * math.sin(angle * 2))
      ..drawPath(
        Path()
          ..moveTo(59, 38)
          ..lineTo(114, 17)
          ..lineTo(93, 61)
          ..lineTo(79, 45)
          ..close(),
        Paint()..color = Colors.white,
      )
      ..drawPath(
        Path()
          ..moveTo(77, 44)
          ..lineTo(114, 17)
          ..lineTo(84, 51)
          ..lineTo(76, 58)
          ..close(),
        Paint()..color = const Color(0xFF84A898),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_Landscape oldDelegate) =>
      sky != oldDelegate.sky || animation != oldDelegate.animation;
}
