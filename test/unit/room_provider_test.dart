import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/core/errors/app_exception.dart';
import 'package:lametna/core/errors/error_mapper.dart';
import 'package:lametna/core/utils/server_clock.dart';
import 'package:lametna/models/models.dart';
import 'package:lametna/providers/core_providers.dart';
import 'package:lametna/providers/room_provider.dart';
import 'package:lametna/services/supabase_service.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Service extends Mock implements SupabaseService {}

class _Client extends Mock implements SupabaseClient {}

class _Channel extends Fake implements RealtimeChannel {
  @override
  RealtimeChannel onPostgresChanges({
    required PostgresChangeEvent event,
    String? schema,
    String? table,
    PostgresChangeFilter? filter,
    List<PostgresChangeFilter>? filters,
    List<String>? select,
    required void Function(PostgresChangePayload payload) callback,
  }) => this;

  @override
  RealtimeChannel subscribe([
    void Function(RealtimeSubscribeStatus status, Object? error)? callback,
    Duration? timeout,
  ]) => this;
}

void main() {
  const Room room = Room(
    id: 'room',
    code: 'ABC123',
    gameKey: 'true_false',
    hostId: 'host',
    status: RoomStatus.playing,
  );
  const GameSession session = GameSession(
    id: 'session',
    roomId: 'room',
    gameKey: 'true_false',
    status: 'running',
  );
  final GameRound round = GameRound(
    id: 'round',
    sessionId: 'session',
    index: 1,
    phase: 'active',
    endsAt: DateTime.utc(2030),
  );

  late _Service service;
  late _Client client;
  late _Channel channel;
  late ProviderContainer container;

  setUp(() {
    service = _Service();
    client = _Client();
    channel = _Channel();
    when(() => client.channel(any())).thenReturn(channel);
    when(() => client.removeChannel(channel)).thenAnswer((_) async => 'ok');
    when(() => service.fetchRoom('room')).thenAnswer((_) async => room);
    when(
      () => service.fetchRoomPlayers('room'),
    ).thenAnswer((_) async => <RoomPlayer>[]);
    when(
      () => service.fetchMessages('room', limit: any(named: 'limit')),
    ).thenAnswer((_) async => <ChatMessage>[]);
    when(
      () => service.fetchActiveSession('room'),
    ).thenAnswer((_) async => session);
    when(
      () => service.fetchCurrentRound('session'),
    ).thenAnswer((_) async => round);
    when(
      () => service.fetchMyRoundStatus('round'),
    ).thenAnswer((_) async => <String, dynamic>{'submitted': true});

    container = ProviderContainer(
      overrides: <Override>[
        supabaseServiceProvider.overrideWithValue(service),
        supabaseClientProvider.overrideWithValue(client),
        isOnlineProvider.overrideWithValue(true),
        serverClockProvider.overrideWithValue(
          ServerClock.withOffset(Duration.zero),
        ),
      ],
    );
    addTearDown(container.dispose);
  });

  test('a missing optional round status RPC does not block the room', () async {
    when(() => service.fetchMyRoundStatus('round')).thenThrow(
      const PostgrestException(
        message:
            'Could not find the function public.my_round_status in the schema cache',
        code: 'PGRST202',
      ),
    );

    final ProviderSubscription<AsyncValue<RoomState>> listener = container
        .listen(roomControllerProvider('room'), (_, __) {});
    addTearDown(listener.close);

    final RoomState state = await container.read(
      roomControllerProvider('room').future,
    );

    expect(state.room, same(room));
    expect(state.round, same(round));
    expect(state.hasSubmitted, isFalse);
    verify(() => service.fetchMyRoundStatus('round')).called(1);
  });

  test('a missing round column is still surfaced', () async {
    when(() => service.fetchCurrentRound('session')).thenThrow(
      ErrorMapper.map(
        const PostgrestException(
          message:
              "Could not find the 'next_round_at' column of 'rounds' in the schema cache",
          code: '400',
        ),
      ),
    );

    final ProviderSubscription<AsyncValue<RoomState>> listener = container
        .listen(roomControllerProvider('room'), (_, __) {});
    addTearDown(listener.close);

    await expectLater(
      container.read(roomControllerProvider('room').future),
      throwsA(
        isA<AppException>().having(
          (AppException e) => e.code,
          'code',
          'SCHEMA_MISSING',
        ),
      ),
    );
    verifyNever(() => service.fetchMyRoundStatus('round'));
  });

  test(
    'unrelated status errors are not silently treated as a missing schema',
    () async {
      when(() => service.fetchMyRoundStatus('round')).thenThrow(
        ErrorMapper.map(
          const PostgrestException(
            message: 'private database message',
            code: 'XX000',
          ),
        ),
      );

      final ProviderSubscription<AsyncValue<RoomState>> listener = container
          .listen(roomControllerProvider('room'), (_, __) {});
      addTearDown(listener.close);

      await expectLater(
        container.read(roomControllerProvider('room').future),
        throwsA(
          isA<AppException>().having(
            (AppException e) => e.code,
            'code',
            'SERVER_ERROR',
          ),
        ),
      );
    },
  );

  test('available status restores the submitted flag', () async {
    final ProviderSubscription<AsyncValue<RoomState>> listener = container
        .listen(roomControllerProvider('room'), (_, __) {});
    addTearDown(listener.close);

    final RoomState state = await container.read(
      roomControllerProvider('room').future,
    );

    expect(state.hasSubmitted, isTrue);
  });
}
