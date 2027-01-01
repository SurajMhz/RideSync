// The six bars match the RideSync mark. The artwork scales without image assets.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

class RideMark extends StatelessWidget {
  const RideMark({super.key});
  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(33, 27),
    painter: _Mark(Theme.of(context).colorScheme.onSurface),
  );
}

class _Mark extends CustomPainter {
  const _Mark(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..strokeWidth = 4.6
      ..strokeCap = StrokeCap.round;
    canvas.scale(size.width / 44, size.height / 36);
    canvas.translate(22, 18);
    canvas.skew(-.23, 0);
    const heights = [3.0, 9.0, 15.0, 6.5, 11.0, 3.0];
    for (var i = 0; i < heights.length; i++) {
      final x = -17.5 + i * 7;
      canvas.drawLine(Offset(x, -heights[i]), Offset(x, heights[i]), pen);
    }
  }

  @override
  bool shouldRepaint(_Mark old) => old.color != color;
}

class RideArt extends StatelessWidget {
  const RideArt({super.key, this.compact = false});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final art = RepaintBoundary(
      child: CustomPaint(
        painter: _Landscape(
          scheme.brightness == Brightness.dark,
          scheme.tertiary,
        ),
      ),
    );
    if (reduced) return art;
    final disc = Hero(tag: 'ride-art', child: art);
    if (compact) return disc;
    // The entrance finishes once. No ticker runs while the rider is parked.
    return TweenAnimationBuilder<double>(
      duration: const Duration(milliseconds: 540),
      curve: Curves.easeOutCubic,
      tween: Tween(begin: 0, end: 1),
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: child,
        ),
      ),
      child: disc,
    );
  }
}

class SongHeading extends StatelessWidget {
  const SongHeading({
    super.key,
    required this.id,
    required this.title,
    required this.artist,
  });
  final String id, title, artist;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        const SizedBox.square(dimension: 76, child: RideArt(compact: true)),
        const SizedBox(width: 12),
        Expanded(
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            child: Column(
              key: ValueKey(id),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: text.headlineSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (artist.isNotEmpty)
                  Text(
                    artist,
                    style: text.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Landscape extends CustomPainter {
  const _Landscape(this.dark, this.amber);
  final bool dark;
  final Color amber;

  // The road and the mountains are drawn on a 320-unit square.
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final edge = math.min(size.shortestSide, 380.0);
    canvas.save();
    canvas.translate((size.width - edge) / 2, (size.height - edge) / 2);
    canvas.scale(edge / 320);
    const center = Offset(160, 160);
    final ink = const Color(0xFF132D2A);
    final ivory = const Color(0xFFFFEDC9);
    final paint = Paint();
    final edgeTint = dark ? ivory : ink;
    // Finely scored grooves reference the face of a record.
    for (int i = 0; i < 4; i++) {
      canvas.drawCircle(
        center,
        136 + i * 4.5,
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8
          ..color = edgeTint.withValues(alpha: .16 - i * .03),
      );
    }
    paint.style = PaintingStyle.fill;
    canvas.save();
    const disc = Rect.fromLTWH(28, 28, 264, 264);
    canvas.clipPath(Path()..addOval(disc), doAntiAlias: true);
    canvas.drawRect(
      disc,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dark
              ? const [Color(0xFF274343), Color(0xFF798A79), Color(0xFFF0B768)]
              : const [Color(0xFFE3E8D9), Color(0xFFF6EAC9), Color(0xFFFFD38C)],
          stops: const [0, .29, .58],
        ).createShader(disc),
    );
    const sun = Offset(170, 121);
    canvas.drawCircle(sun, 43, paint..color = dark ? ivory : amber);
    for (int i = 0; i < 3; i++) {
      canvas.drawCircle(
        sun,
        48 + i * 7.0,
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = .65
          ..color = (dark ? ivory : amber).withValues(alpha: .58 - i * .17),
      );
    }
    paint.style = PaintingStyle.fill;
    // An equalizer silhouette in the distance, fading into the foothills.
    for (int i = 0; i < 74; i++) {
      final x = 12.0 + i * 4;
      final top =
          107 +
          math.sin(x * .051) * 14 +
          math.cos(x * .117) * 6 +
          math.sin(x * .39) * 5 +
          math.cos(x * .72) * 6;
      final y = top + 37 * math.exp(-math.pow((x - 172) / 50, 2));
      canvas.drawLine(
        Offset(x, y),
        Offset(x, 196),
        paint
          ..color = ink.withValues(alpha: dark ? .34 : .23)
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
    }
    void ridge(
      List<double> heights,
      Color color,
      int seed, {
      double trees = 0,
    }) {
      final rand = math.Random(seed);
      final path = Path()..moveTo(24, 300);
      for (var x = 24.0; x <= 296; x += 1.0) {
        final step = (x - 24) / 272 * (heights.length - 1);
        final k = step.floor();
        final y =
            heights[k] +
            (heights[math.min(heights.length - 1, k + 1)] - heights[k]) *
                (step - k) +
            math.sin(x * .23 + seed) * 1.75 +
            rand.nextDouble() * 1.4;
        path.lineTo(x, y);
        if (trees > 0 && rand.nextDouble() > .55) {
          final h = (2 + rand.nextDouble() * trees) * (x - 158).abs() / 140;
          path
            ..lineTo(x - 1.6, y)
            ..lineTo(x, y - h)
            ..lineTo(x + 1.2, y);
        }
      }
      path
        ..lineTo(296, 300)
        ..close();
      canvas.drawPath(path, paint..color = color);
    }

    ridge(
      [115, 124, 98, 116, 129, 145, 133, 147, 129, 115, 123, 103, 118],
      dark ? const Color(0xFF47605A) : const Color(0xFF91A997),
      24,
    );
    ridge(
      [102, 116, 127, 134, 151, 163, 147, 165, 154, 134, 140, 119, 111],
      dark ? const Color(0xFF344E49) : const Color(0xFF607F70),
      5,
      trees: 5,
    );
    ridge(
      [120, 137, 151, 158, 174, 168, 173, 183, 162, 155, 146, 127, 131],
      dark ? const Color(0xFF203E39) : const Color(0xFF335B50),
      10,
      trees: 10,
    );
    ridge(
      [151, 160, 173, 183, 180, 189, 187, 182, 185, 166, 150, 156, 138],
      ink,
      11,
      trees: 15,
    );
    // Switchbacks narrow into the valley, with the amber line marking the beat.
    final road = Path()
      ..moveTo(166, 183)
      ..cubicTo(149, 188, 209, 190, 188, 198)
      ..cubicTo(173, 204, 95, 203, 117, 222)
      ..cubicTo(145, 244, 258, 227, 189, 303)
      ..lineTo(121, 303)
      ..cubicTo(247, 232, 112, 253, 102, 220)
      ..cubicTo(96, 199, 177, 203, 185, 196)
      ..cubicTo(194, 191, 150, 188, 166, 183)
      ..close();
    canvas.drawPath(road, paint..color = ivory);
    final stripe = Path()
      ..moveTo(157, 296)
      ..cubicTo(257, 228, 127, 248, 109, 221)
      ..cubicTo(95, 201, 176, 205, 187, 197);
    canvas.drawPath(
      stripe,
      paint
        ..color = amber
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    for (final (x, y, r) in [
      (160.0, 237.0, 3.7),
      (135.0, 232.5, 2.9),
      (118.0, 226.0, 2.2),
    ]) {
      canvas.drawCircle(
        Offset(x, y),
        r + 1.4,
        paint
          ..color = ink
          ..style = PaintingStyle.fill,
      );
      canvas.drawCircle(Offset(x, y), r, paint..color = amber);
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Landscape old) => old.dark != dark || old.amber != amber;
}
