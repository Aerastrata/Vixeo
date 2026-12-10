import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/seerr_service.dart';
import 'discover_controller.dart';
import 'discover_item.dart';

/// What a Discover title's primary button says and shows, given where it is:
/// requestable, already asked for, on its way, or here. Shared by the detail
/// page and the spotlight so the two can't word the same state differently.
(IconData, String) discoverPrimaryAction(
  DiscoverTag tag, {
  bool busy = false,
}) => switch (tag) {
  DiscoverTag.request when busy => (Icons.hourglass_top_rounded, 'Requesting…'),
  DiscoverTag.request => (Icons.add_rounded, 'Request'),
  DiscoverTag.pending => (Icons.schedule_rounded, 'Requested'),
  DiscoverTag.comingSoon => (Icons.event_rounded, 'Coming Soon'),
  DiscoverTag.available => (Icons.check_rounded, 'Available'),
};

/// Requests [item] when it can be requested; otherwise says where it has got
/// to, so the press always answers rather than doing nothing. Returns once the
/// request has landed (or failed).
Future<void> requestDiscoverItem(
  BuildContext context,
  WidgetRef ref,
  DiscoverItem item,
) async {
  void toast(String message) {
    if (!context.mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  final tag = item.tagWithLocalOverride(ref.read(requestedTmdbIdsProvider));
  if (tag != DiscoverTag.request) {
    toast(switch (tag) {
      DiscoverTag.available => '"${item.title}" is already available.',
      DiscoverTag.pending => '"${item.title}" is already requested.',
      DiscoverTag.comingSoon => '"${item.title}" is requested — coming soon.',
      DiscoverTag.request => '',
    });
    return;
  }
  try {
    await ref
        .read(seerrServiceProvider)
        .requestMedia(mediaType: item.mediaType, tmdbId: item.tmdbId);
    ref.read(requestedTmdbIdsProvider.notifier).add(item.tmdbId);
    toast('Requested "${item.title}".');
  } catch (e) {
    toast('Could not request "${item.title}": $e');
  }
}
