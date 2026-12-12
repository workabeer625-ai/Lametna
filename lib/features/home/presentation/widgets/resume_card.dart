import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_theme.dart';
import '../../../../core/widgets/design_kit.dart';
import '../../../../models/models.dart';
import '../../../../providers/rooms_provider.dart';

class ResumeCard extends ConsumerWidget {
  const ResumeCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Room? room = ref.watch(myActiveRoomProvider).valueOrNull;
    if (room == null) return const SizedBox.shrink();
    final AppLocalizations l10n = context.l10n;
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color ink = dark ? AppColors.inkLight : AppColors.inkDark;
    final String status = l10n.t('room_${room.status.name}');
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: GlassCard(
        glowColor: AppColors.green,
        padding: const EdgeInsets.all(15),
        onTap: () {
          ref.invalidate(myActiveRoomProvider);
          context.push('/room/${room.id}');
        },
        child: Row(
          children: <Widget>[
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                gradient: AppGradients.from(AppColors.green),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: AppColors.white,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    l10n.t('resume_match'),
                    style: TextStyle(
                      fontFamily: AppTheme.fontDisplay,
                      fontWeight: FontWeight.w900,
                      fontSize: 15,
                      color: ink,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${room.title.isEmpty ? room.code : room.title} · $status',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: dark ? AppColors.mutedLight : AppColors.mutedDark,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.arrow_forward_rounded,
              color: AppColors.green,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}
