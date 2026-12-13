import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/app/localization/app_localizations.dart';
import 'package:lametna/app/theme/app_theme.dart';
import 'package:lametna/features/leaderboard/presentation/leaderboard_screen.dart';
import 'package:lametna/models/models.dart';
import 'package:lametna/providers/auth_provider.dart';
import 'package:lametna/providers/leaderboard_provider.dart';

class _EmptyProfile extends ProfileController {
  @override
  Future<Profile?> build() async => null;
}

const List<LeaderboardEntry> _entries = <LeaderboardEntry>[
  LeaderboardEntry(
    rank: 1,
    userId: 'first',
    nickname: 'عبير علي',
    avatarKey: 'star',
    points: 45,
  ),
  LeaderboardEntry(
    rank: 2,
    userId: 'second',
    nickname: 'لاعب ثاني',
    avatarKey: 'star',
    points: 30,
  ),
  LeaderboardEntry(
    rank: 3,
    userId: 'third',
    nickname: 'لاعب ثالث',
    avatarKey: 'star',
    points: 20,
  ),
];

Widget _wrap(List<LeaderboardEntry> entries, {double textScale = 1}) =>
    ProviderScope(
      overrides: <Override>[
        leaderboardProvider.overrideWith((ref) async => entries),
        profileProvider.overrideWith(_EmptyProfile.new),
      ],
      child: MaterialApp(
        locale: const Locale('ar'),
        theme: AppTheme.light('ar'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child ?? const SizedBox.shrink(),
        ),
        home: const LeaderboardScreen(),
      ),
    );

Finder _bar(double height) => find.byWidgetPredicate(
  (Widget widget) =>
      widget is Container &&
      widget.constraints?.minHeight == height &&
      widget.constraints?.maxHeight == height &&
      widget.decoration is BoxDecoration,
);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  testWidgets('podium fits its crown and aligns full-width bars', (
    WidgetTester tester,
  ) async {
    _viewport(tester, const Size(412, 900));
    await tester.pumpWidget(_wrap(_entries));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(tester.takeException(), isNull);
    expect(find.text('👑'), findsOneWidget);
    expect(find.text('عبير علي'), findsOneWidget);
    expect(find.text('45'), findsOneWidget);
    expect(_bar(150), findsOneWidget);
    expect(_bar(112), findsOneWidget);
    expect(_bar(92), findsOneWidget);
    expect(tester.getSize(_bar(150)).width, greaterThan(100));
    expect(
      tester.getRect(_bar(150)).bottom,
      closeTo(tester.getRect(_bar(112)).bottom, 0.01),
    );
    expect(
      tester.getRect(_bar(150)).bottom,
      closeTo(tester.getRect(_bar(92)).bottom, 0.01),
    );

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'podium remains scrollable at large text scale on a narrow phone',
    (WidgetTester tester) async {
      _viewport(tester, const Size(320, 700));
      await tester.pumpWidget(_wrap(_entries, textScale: 1.3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(tester.takeException(), isNull);
      expect(find.text('👑'), findsOneWidget);
      expect(tester.getSize(_bar(150)).width, greaterThan(70));
      expect(
        tester.getRect(find.text('👑')).bottom,
        lessThan(tester.getRect(find.text('عبير علي')).top),
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('one player still sizes the podium without empty spots', (
    WidgetTester tester,
  ) async {
    _viewport(tester, const Size(320, 700));
    await tester.pumpWidget(_wrap(_entries.take(1).toList()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(tester.takeException(), isNull);
    expect(find.text('👑'), findsOneWidget);
    expect(find.text('🥇'), findsOneWidget);
    expect(find.text('🥈'), findsNothing);
    expect(find.text('🥉'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
