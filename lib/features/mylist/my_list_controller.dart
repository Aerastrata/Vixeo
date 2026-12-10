import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../auth/auth_controller.dart';

/// Everything the active profile has favorited ("My List"), sorted by name.
final myListProvider = FutureProvider.autoDispose<List<BaseItemDto>>((
  ref,
) async {
  final service = ref.watch(jellyfinServiceProvider);
  return service.getFavorites();
});
