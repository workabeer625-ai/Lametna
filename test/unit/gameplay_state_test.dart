import 'package:flutter_test/flutter_test.dart';
import 'package:lametna/models/models.dart';

void main() {
  group('reliable gameplay state', () {
    test(
      'round results expose per-player points including vote-only games',
      () {
        final GameRound round = GameRound.fromMap(<String, dynamic>{
          'id': 'r1',
          'session_id': 's1',
          'round_index': 1,
          'phase': 'revealed',
          'ends_at': '2030-01-01T00:00:00Z',
          'resolved_at': '2030-01-01T00:00:01Z',
          'next_round_at': '2030-01-01T00:00:08Z',
          'result': <String, dynamic>{
            'points': <String, dynamic>{'u1': 13, 'u2': 0},
          },
        });
        expect(round.isResolved, isTrue);
        expect(round.pointsFor('u1'), 13);
        expect(round.pointsFor('u2'), 0);
        expect(round.pointsFor('unknown'), 0);
        expect(round.pointsFor(null), 0);
        expect(round.nextRoundAt, DateTime.parse('2030-01-01T00:00:08Z'));
      },
    );

    test('session pause is separate from match status', () {
      final GameSession session = GameSession.fromMap(<String, dynamic>{
        'id': 's1',
        'room_id': 'room',
        'game_key': 'true_false',
        'status': 'running',
        'paused_at': '2030-01-01T00:00:02Z',
      });
      expect(session.isRunning, isTrue);
      expect(session.isPaused, isTrue);
      expect(session.isFinished, isFalse);
    });

    test('a paused room remains discoverable and rejoinable', () {
      final Room room = Room.fromMap(<String, dynamic>{
        'id': 'room',
        'code': 'ABC123',
        'game_key': 'true_false',
        'host_id': 'host',
        'status': 'paused',
      });
      expect(room.isJoinable, isTrue);
      expect(room.status, RoomStatus.paused);
    });
  });
}
