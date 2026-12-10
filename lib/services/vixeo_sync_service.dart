import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/auth/auth_controller.dart';
import 'jellyfin_service.dart';

/// An account's synced preference blob as returned by the Vixeo server plugin.
/// [data] is the opaque document Vixeo chooses to sync; the rest is the
/// metadata the plugin owns for conflict-free multi-device writes.
class VixeoPreferences {
  const VixeoPreferences({
    required this.data,
    required this.version,
    required this.updatedAt,
    this.updatedByDevice,
  });

  final Map<String, dynamic> data;
  final int version;
  final DateTime? updatedAt;
  final String? updatedByDevice;

  static const empty = VixeoPreferences(
    data: <String, dynamic>{},
    version: 0,
    updatedAt: null,
  );

  factory VixeoPreferences.fromJson(Map<String, dynamic> json) {
    final raw = json['data'];
    return VixeoPreferences(
      data: raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{},
      version: json['version'] is int ? json['version'] as int : 0,
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      updatedByDevice: json['updatedByDevice']?.toString(),
    );
  }
}

/// A single message from the live Sync stream. [type] mirrors the server's SSE
/// `event:` field (`preferences`, `playback.start`, `playback.progress`,
/// `playback.stop`); [data] is the parsed payload.
class VixeoSyncEvent {
  const VixeoSyncEvent(this.type, this.data);

  final String type;
  final Map<String, dynamic> data;

  bool get isPreferences => type == 'preferences';
  bool get isPlayback => type.startsWith('playback.');
}

/// Thrown by [VixeoSyncService.putPreferences] when the server rejects a write
/// because it was based on a stale version. [current] is the authoritative
/// server state the caller should merge against before retrying.
class VixeoPreferencesConflict implements Exception {
  const VixeoPreferencesConflict(this.current);

  final VixeoPreferences current;

  @override
  String toString() =>
      'VixeoPreferencesConflict(serverVersion: ${current.version})';
}

/// Client for the Vixeo companion server plugin (routes under `/Vixeo`). Reuses
/// the active Jellyfin session's base URL and access token, so it is only usable
/// once the user is signed in.
class VixeoSyncService {
  VixeoSyncService(this._ref);

  final Ref _ref;

  JellyfinService get _jf => _ref.read(jellyfinServiceProvider);

  /// A dio bound to the current server + Jellyfin token, or null when signed
  /// out. The token alone identifies the user and device to the plugin.
  Dio? _dio() {
    final base = _jf.baseUrl;
    final token = _jf.token;
    if (base == null || token == null) return null;
    return Dio(
      BaseOptions(
        baseUrl: base,
        headers: {'Authorization': 'MediaBrowser Token="$token"'},
        connectTimeout: const Duration(seconds: 10),
        // No receive timeout: the Sync stream is intentionally long-lived.
      ),
    );
  }

  bool get isAvailable => _jf.baseUrl != null && _jf.token != null;

  /// Reads the account's current preference blob. Returns [VixeoPreferences.empty]
  /// when signed out.
  Future<VixeoPreferences> getPreferences() async {
    final dio = _dio();
    if (dio == null) return VixeoPreferences.empty;
    final res = await dio.get<Map<String, dynamic>>('/Vixeo/Preferences');
    return VixeoPreferences.fromJson(res.data ?? const {});
  }

  /// Writes the account's preference blob using optimistic concurrency. Pass the
  /// [baseVersion] the edit was made against (or a negative value to force).
  /// Throws [VixeoPreferencesConflict] if the server has a newer version.
  Future<VixeoPreferences> putPreferences(
    Map<String, dynamic> data, {
    required int baseVersion,
  }) async {
    final dio = _dio();
    if (dio == null) return VixeoPreferences.empty;
    try {
      final res = await dio.put<Map<String, dynamic>>(
        '/Vixeo/Preferences',
        data: {'data': data, 'baseVersion': baseVersion},
      );
      return VixeoPreferences.fromJson(res.data ?? const {});
    } on DioException catch (e) {
      if (e.response?.statusCode == 409) {
        final body = e.response?.data;
        throw VixeoPreferencesConflict(
          VixeoPreferences.fromJson(
            body is Map<String, dynamic> ? body : const {},
          ),
        );
      }
      rethrow;
    }
  }

  /// The live event stream. Opens the SSE endpoint and yields parsed events,
  /// transparently reconnecting with backoff if the connection drops. The stream
  /// ends only when the subscription is cancelled or the session is gone.
  Stream<VixeoSyncEvent> events() async* {
    var backoff = const Duration(seconds: 2);
    const maxBackoff = Duration(seconds: 30);

    while (true) {
      final dio = _dio();
      if (dio == null) return; // signed out — nothing to stream

      try {
        final res = await dio.get<ResponseBody>(
          '/Vixeo/Sync/Stream',
          options: Options(responseType: ResponseType.stream),
        );
        final body = res.data;
        if (body == null) {
          await Future<void>.delayed(backoff);
          continue;
        }

        // A clean connection resets the backoff.
        backoff = const Duration(seconds: 2);
        yield* _parseSse(body.stream);
        // Stream ended without error (server closed) — loop and reconnect.
      } catch (_) {
        // Network blip or server restart: wait, then reconnect with backoff.
      }

      await Future<void>.delayed(backoff);
      backoff = backoff * 2 > maxBackoff ? maxBackoff : backoff * 2;
    }
  }

  /// Turns a raw SSE byte stream into [VixeoSyncEvent]s. Accumulates lines until
  /// a blank line delimits a frame, tracking the last `event:` name and joining
  /// multi-line `data:` fields per the SSE spec. Comment lines (`:`) are ignored,
  /// which is how the plugin's keep-alive heartbeats pass by silently.
  Stream<VixeoSyncEvent> _parseSse(Stream<Uint8List> bytes) async* {
    final lines = bytes
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    var event = 'message';
    final data = StringBuffer();

    await for (final line in lines) {
      if (line.isEmpty) {
        // Frame boundary: dispatch what we've gathered.
        if (data.isNotEmpty) {
          final parsed = _decode(event, data.toString());
          if (parsed != null) yield parsed;
        }
        event = 'message';
        data.clear();
        continue;
      }
      if (line.startsWith(':')) continue; // comment / keep-alive
      if (line.startsWith('event:')) {
        event = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.write('\n');
        data.write(line.substring(5).trimLeft());
      }
    }
  }

  VixeoSyncEvent? _decode(String event, String data) {
    try {
      final decoded = jsonDecode(data);
      return VixeoSyncEvent(
        event,
        decoded is Map<String, dynamic> ? decoded : {'value': decoded},
      );
    } catch (_) {
      return null; // non-JSON payload — skip
    }
  }
}

final vixeoSyncServiceProvider = Provider<VixeoSyncService>(
  (ref) => VixeoSyncService(ref),
);
