import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/localization/app_localizations.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_theme.dart';
import '../../../core/errors/error_mapper.dart';
import '../../../core/extensions/context_ext.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/design_kit.dart';
import '../../../models/models.dart';
import '../../../providers/core_providers.dart';
import '../engine/game_definition.dart';

/// Result and next-round transition stay separate from gameplay. Scores are
/// authoritative and are shown even for vote-only games without answer rows.
class RoundResultView extends StatelessWidget {
  const RoundResultView({
    super.key,
    required this.ctx,
    required this.definition,
  });

  final GameRoundContext ctx;
  final GameDefinition definition;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final GameRound round = ctx.state.round!;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color ink = dark ? AppColors.inkLight : AppColors.inkDark;
    final int points = round.pointsFor(ctx.myUserId);
    final Widget? custom = definition.buildRoundResult(context, ctx);

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: FadeInUp(
            child: GlassCard(
              padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
              glowColor: points > 0 ? AppColors.gold : AppColors.plum,
              child: Row(
                children: <Widget>[
                  Container(
                    width: 45,
                    height: 45,
                    decoration: BoxDecoration(
                      gradient: AppGradients.gold,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.emoji_events_rounded,
                      size: 24,
                      color: AppColors.espresso,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          l10n.t('round_results'),
                          style: TextStyle(
                            fontFamily: AppTheme.fontDisplay,
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.t('round_of', <String, String>{
                            'current': '${round.index}',
                            'total':
                                '${ctx.state.session?.totalRounds ?? round.index}',
                          }),
                          style: TextStyle(
                            fontSize: 12,
                            color: dark
                                ? AppColors.mutedLight
                                : AppColors.mutedDark,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      Text(
                        points > 0 ? '+$points' : '$points',
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          color: points > 0 ? AppColors.gold : ink,
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        l10n.t('round_points'),
                        style: TextStyle(
                          fontSize: 10,
                          color: dark
                              ? AppColors.mutedLight
                              : AppColors.mutedDark,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(child: custom ?? _ScoreBoard(ctx: ctx)),
        SizedBox(height: 91, child: _MiniScores(ctx: ctx)),
        _TransitionBar(ctx: ctx),
      ],
    );
  }
}

class _TransitionBar extends ConsumerStatefulWidget {
  const _TransitionBar({required this.ctx});
  final GameRoundContext ctx;

  @override
  ConsumerState<_TransitionBar> createState() => _TransitionBarState();
}

class _TransitionBarState extends ConsumerState<_TransitionBar> {
  bool _busy = false;

  Future<void> _continue() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.ctx.controller.advanceRound();
    } catch (e) {
      if (mounted)
        context.showSnack(
          ErrorMapper.map(e).localized(context.l10n.languageCode),
          error: true,
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(tickerProvider);
    final AppLocalizations l10n = context.l10n;
    final GameRound round = widget.ctx.state.round!;
    final bool finalRound =
        round.gameOver ||
        round.index >= (widget.ctx.state.session?.totalRounds ?? round.index);
    final bool paused = widget.ctx.state.session?.isPaused == true;
    final DateTime? next = round.nextRoundAt;
    final int remaining = next == null
        ? 0
        : (ref.read(serverClockProvider).remaining(next).inMilliseconds / 1000)
              .ceil()
              .clamp(0, 60)
              .toInt();
    final Color muted = Theme.of(context).brightness == Brightness.dark
        ? AppColors.mutedLight
        : AppColors.mutedDark;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (remaining > 0 && !paused)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                l10n.t(
                  finalRound ? 'final_results_in' : 'next_round_in',
                  <String, String>{'seconds': '$remaining'},
                ),
                style: TextStyle(
                  fontSize: 12,
                  color: muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          GradientButton(
            label: _busy
                ? l10n.t('continuing')
                : l10n.t(finalRound ? 'show_final_results' : 'next_round'),
            icon: finalRound
                ? Icons.emoji_events_rounded
                : Icons.arrow_forward_rounded,
            height: 50,
            loading: _busy,
            onTap: _busy || paused ? null : _continue,
          ),
        ],
      ),
    );
  }
}

class _ScoreBoard extends StatelessWidget {
  const _ScoreBoard({required this.ctx});
  final GameRoundContext ctx;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color ink = dark ? AppColors.inkLight : AppColors.inkDark;
    final Color muted = dark ? AppColors.mutedLight : AppColors.mutedDark;
    final List<RoomPlayer> players = <RoomPlayer>[...ctx.state.activePlayers]
      ..sort((RoomPlayer a, RoomPlayer b) => b.score.compareTo(a.score));

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            l10n.t('scoreboard'),
            style: TextStyle(
              fontFamily: AppTheme.fontDisplay,
              fontSize: 17,
              fontWeight: FontWeight.w900,
              color: ink,
            ),
          ),
        ),
        ...List<Widget>.generate(players.length, (int i) {
          final RoomPlayer p = players[i];
          final int gain = ctx.state.round?.pointsFor(p.userId) ?? 0;
          final bool top = i == 0;
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: FadeInUp(
              delay: Duration(milliseconds: 35 * (i < 8 ? i : 8)),
              offset: 8,
              child: GlassCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                glowColor: top ? AppColors.gold : null,
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 24,
                      child: Text(
                        '${i + 1}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: AppTheme.fontDisplay,
                          color: top ? AppColors.gold : muted,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    AppAvatar(avatarKey: p.avatarKey, size: 34),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        p.nickname,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: ink,
                        ),
                      ),
                    ),
                    if (gain > 0)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: GlassPill(
                          label: '+$gain',
                          color: AppColors.green,
                          dense: true,
                        ),
                      ),
                    Text(
                      '${p.score}',
                      style: TextStyle(
                        fontFamily: AppTheme.fontDisplay,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: top ? AppColors.gold : ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ],
    );
  }
}

class _MiniScores extends StatelessWidget {
  const _MiniScores({required this.ctx});
  final GameRoundContext ctx;

  @override
  Widget build(BuildContext context) {
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color muted = dark ? AppColors.mutedLight : AppColors.mutedDark;
    final List<RoomPlayer> players = <RoomPlayer>[...ctx.state.activePlayers]
      ..sort((RoomPlayer a, RoomPlayer b) => b.score.compareTo(a.score));
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: players.length,
      separatorBuilder: (_, __) => const SizedBox(width: 12),
      itemBuilder: (_, int i) {
        final RoomPlayer p = players[i];
        final bool top = i == 0;
        return SizedBox(
          width: 64,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 39,
                height: 39,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: top
                      ? AppGradients.gold
                      : AppGradients.from(AppColors.forSeed(p.userId)),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  '${p.score}',
                  style: TextStyle(
                    fontFamily: AppTheme.fontDisplay,
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    color: top ? AppColors.espresso : AppColors.white,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                p.nickname,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: muted,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
