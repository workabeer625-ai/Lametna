import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';
import 'core_providers.dart';

final StateProvider<String?> publicRoomsFilterProvider = StateProvider<String?>(
  (Ref ref) => null,
);

final AutoDisposeFutureProvider<List<Room>> publicRoomsProvider =
    FutureProvider.autoDispose<List<Room>>((Ref ref) {
      final String? gameKey = ref.watch(publicRoomsFilterProvider);
      return ref
          .watch(supabaseServiceProvider)
          .fetchPublicRooms(gameKey: gameKey);
    });

/// The room and match are server-owned; this provider is invalidated on resume.
final AutoDisposeFutureProvider<Room?> myActiveRoomProvider =
    FutureProvider.autoDispose<Room?>(
      (Ref ref) => ref.watch(supabaseServiceProvider).fetchMyActiveRoom(),
    );
