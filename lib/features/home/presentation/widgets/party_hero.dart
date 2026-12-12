import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_theme.dart';
import '../../../../core/widgets/design_kit.dart';

/// The first screen should feel like a party, not a dashboard.
class PartyHero extends StatelessWidget {
  const PartyHero({super.key});

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final double textWidth = (MediaQuery.sizeOf(context).width - 175)
        .clamp(145.0, 245.0)
        .toDouble();
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: Container(
        constraints: const BoxConstraints(minHeight: 244),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              Color(0xFF33203B),
              Color(0xFF17162B),
              Color(0xFF102E2A),
            ],
            stops: <double>[0, .56, 1],
          ),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: AppColors.gold.op(.33)),
          boxShadow: AppTheme.glow(
            AppColors.plum,
            opacity: .28,
            blur: 30,
            y: 12,
          ),
        ),
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(painter: _PartyPainter()),
              ),
            ),
            PositionedDirectional(
              top: 18,
              end: 18,
              child: Transform.rotate(
                angle: -.15,
                child: const _FloatingTile(
                  emoji: '🎲',
                  color: AppColors.gold,
                  size: 57,
                ),
              ),
            ),
            PositionedDirectional(
              top: 89,
              end: 43,
              child: Transform.rotate(
                angle: .15,
                child: const _FloatingTile(
                  emoji: '⚡',
                  color: AppColors.rose,
                  size: 49,
                ),
              ),
            ),
            PositionedDirectional(
              bottom: 21,
              end: 18,
              child: Transform.rotate(
                angle: -.09,
                child: const _FloatingTile(
                  emoji: '🎭',
                  color: AppColors.teal,
                  size: 49,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 21, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.gold.op(.16),
                      borderRadius: BorderRadius.circular(30),
                      border: Border.all(color: AppColors.gold.op(.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const Icon(
                          Icons.auto_awesome_rounded,
                          color: AppColors.goldLight,
                          size: 14,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          l10n.t('home_hero_kicker'),
                          style: const TextStyle(
                            color: AppColors.goldLight,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: textWidth,
                    child: Text(
                      l10n.t('home_hero_title'),
                      style: const TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        color: AppColors.white,
                        fontSize: 27,
                        height: 1.15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(height: 9),
                  SizedBox(
                    width: textWidth,
                    child: Text(
                      l10n.t('home_hero_body'),
                      style: TextStyle(
                        color: AppColors.white.op(.76),
                        fontSize: 11.5,
                        height: 1.6,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 15),
                  Row(
                    children: <Widget>[
                      GradientButton(
                        label: l10n.t('discover_games'),
                        icon: Icons.explore_rounded,
                        height: 41,
                        expand: false,
                        onTap: () => context.go('/games'),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          l10n.t('games_available'),
                          style: TextStyle(
                            color: AppColors.white.op(.72),
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingTile extends StatelessWidget {
  const _FloatingTile({
    required this.emoji,
    required this.color,
    required this.size,
  });
  final String emoji;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size * .27),
      gradient: AppGradients.from(color),
      boxShadow: AppTheme.glow(color, opacity: .45, blur: 22, y: 7),
      border: Border.all(color: AppColors.white.op(.35)),
    ),
    child: Text(emoji, style: TextStyle(fontSize: size * .48)),
  );
}

class _PartyPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width * .90, size.height * .52);
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (int i = 0; i < 4; i++) {
      paint.color = AppColors.gold.op(.12 - i * .02);
      canvas.drawCircle(center, 48 + i * 28, paint);
    }
    final Paint star = Paint()..color = AppColors.gold.op(.7);
    for (int i = 0; i < 8; i++) {
      final double a = i * math.pi / 4;
      final Offset p =
          center +
          Offset(
            math.cos(a) * (68 + i % 3 * 18),
            math.sin(a) * (62 + i % 3 * 14),
          );
      canvas.drawCircle(p, i.isEven ? 2 : 1, star);
    }
  }

  @override
  bool shouldRepaint(covariant _PartyPainter oldDelegate) => false;
}
