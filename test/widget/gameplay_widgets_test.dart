import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/app/localization/app_localizations.dart';
import 'package:lametna/core/utils/server_clock.dart';
import 'package:lametna/features/games/engine/game_definition.dart';
import 'package:lametna/features/games/presentation/round_result_view.dart';
import 'package:lametna/features/home/presentation/widgets/party_hero.dart';
import 'package:lametna/models/models.dart';
import 'package:lametna/providers/core_providers.dart';
import 'package:lametna/providers/room_provider.dart';

class _Controller extends RoomController {
  bool continued = false;

  @override
  Future<void> advanceRound() async {
    continued = true;
  }
}

Widget _wrap(Widget child) => ProviderScope(
  overrides: <Override>[
    serverClockProvider.overrideWithValue(
      ServerClock.withOffset(Duration.zero),
    ),
    tickerProvider.overrideWith((ref) => const Stream<int>.empty()),
  ],
  child: MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('round result shows points and an explicit next-round action', (
    WidgetTester tester,
  ) async {
    final _Controller controller = _Controller();
    final GameRound round = GameRound(
      id: 'r1',
      sessionId: 's1',
      index: 1,
      phase: 'revealed',
      endsAt: DateTime.now().toUtc(),
      resolvedAt: DateTime.now().toUtc(),
      nextRoundAt: DateTime.now().toUtc().add(const Duration(seconds: 7)),
      result: const <String, dynamic>{
        'points': <String, dynamic>{'u1': 13},
      },
    );
    final GameRoundContext ctx = GameRoundContext(
      roomId: 'room',
      state: RoomState(
        round: round,
        session: const GameSession(
          id: 's1',
          roomId: 'room',
          gameKey: 'true_false',
          status: 'running',
          totalRounds: 2,
        ),
      ),
      controller: controller,
      myUserId: 'u1',
    );
    await tester.pumpWidget(
      _wrap(
        RoundResultView(ctx: ctx, definition: GameRegistry.of('true_false')!),
      ),
    );
    await tester.pump();
    expect(find.text('+13'), findsOneWidget);
    expect(find.text('الجولة التالية'), findsOneWidget);
    await tester.tap(find.text('الجولة التالية'));
    await tester.pump();
    expect(controller.continued, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('home hero has a discover action', (WidgetTester tester) async {
    await tester.pumpWidget(_wrap(const PartyHero()));
    await tester.pump();
    expect(find.text('اكتشف الألعاب'), findsOneWidget);
    expect(find.textContaining('اجمع أصحابك'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
