import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/vixeo_sync_service.dart';
import '../auth/auth_controller.dart';

/// The live Sync stream from the Vixeo server plugin, kept open while anything
/// watches it and transparently reconnecting on drops. Emits preference-change
/// and playback (`playback.*`) events for the signed-in account.
final vixeoSyncStreamProvider = StreamProvider.autoDispose<VixeoSyncEvent>((
  ref,
) {
  final service = ref.watch(vixeoSyncServiceProvider);
  if (!service.isAvailable) return const Stream.empty();
  return service.events();
});

/// Just the live playback/watch events, for UI that reflects what's playing on
/// the account's other devices (continue-watching, "playing elsewhere", etc.).
/// Derived from the single upstream stream, so it doesn't open a second SSE
/// connection.
final vixeoWatchEventsProvider = StreamProvider.autoDispose<VixeoSyncEvent>((
  ref,
) {
  final controller = StreamController<VixeoSyncEvent>();
  ref.onDispose(controller.close);
  ref.listen<AsyncValue<VixeoSyncEvent>>(vixeoSyncStreamProvider, (_, next) {
    final evt = next.asData?.value;
    if (evt != null && evt.isPlayback) controller.add(evt);
  });
  return controller.stream;
});

/// Account-wide preferences, synced through the Vixeo plugin. Pulls on activate,
/// pushes edits with optimistic concurrency, and live-refreshes when another
/// device writes.
class VixeoPreferencesController extends AsyncNotifier<VixeoPreferences> {
  @override
  Future<VixeoPreferences> build() async {
    final service = ref.watch(vixeoSyncServiceProvider);

    // Refresh when another device changes preferences. Skip our own echo and
    // any event that isn't strictly newer than what we already hold.
    ref.listen<AsyncValue<VixeoSyncEvent>>(vixeoSyncStreamProvider, (_, next) {
      final evt = next.asData?.value;
      if (evt == null || !evt.isPreferences) return;

      final self = ref.read(jellyfinServiceProvider).deviceId;
      final byDevice = evt.data['updatedByDevice']?.toString();
      if (self != null && byDevice == self) return;

      final incoming = evt.data['version'];
      final have = state.asData?.value.version ?? 0;
      if (incoming is int && incoming <= have) return;

      _refresh();
    });

    if (!service.isAvailable) return VixeoPreferences.empty;
    return service.getPreferences();
  }

  Future<void> _refresh() async {
    final service = ref.read(vixeoSyncServiceProvider);
    state = await AsyncValue.guard(service.getPreferences);
  }

  /// Shallow-merges [changes] into the account preferences and pushes them. On a
  /// version conflict, adopts the server's current state and retries once with
  /// the same changes layered back on top.
  Future<void> merge(Map<String, dynamic> changes) async {
    final service = ref.read(vixeoSyncServiceProvider);
    var base = state.asData?.value ?? VixeoPreferences.empty;

    Map<String, dynamic> merged() => {...base.data, ...changes};

    try {
      final result = await service.putPreferences(
        merged(),
        baseVersion: base.version,
      );
      state = AsyncData(result);
    } on VixeoPreferencesConflict catch (conflict) {
      base = conflict.current;
      final result = await service.putPreferences(
        merged(),
        baseVersion: base.version,
      );
      state = AsyncData(result);
    }
  }
}

final vixeoPreferencesProvider =
    AsyncNotifierProvider<VixeoPreferencesController, VixeoPreferences>(
      VixeoPreferencesController.new,
    );
