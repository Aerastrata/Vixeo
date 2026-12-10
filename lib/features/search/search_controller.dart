import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';

import '../auth/auth_controller.dart';

/// The current search query (debounced by the screen before being set here).
final searchQueryProvider = StateProvider<String>((ref) => '');

/// Results for the active query. Empty query → no results (the screen shows a
/// prompt instead). Searches only movies and series by name — episodes are
/// deliberately excluded so results read as browsable titles, not scattered
/// individual episodes.
final searchResultsProvider = FutureProvider.autoDispose<List<BaseItemDto>>((
  ref,
) async {
  final query = ref.watch(searchQueryProvider).trim();
  if (query.isEmpty) return const [];

  final service = ref.watch(jellyfinServiceProvider);
  final client = service.client;
  final userId = service.userId!;

  final res = await client.getItemsApi().getItems(
    userId: userId,
    searchTerm: query,
    recursive: true,
    includeItemTypes: [BaseItemKind.movie, BaseItemKind.series],
    fields: const [ItemFields.overview, ItemFields.primaryImageAspectRatio],
    limit: 60,
  );
  return res.data?.items?.toList() ?? const [];
});
