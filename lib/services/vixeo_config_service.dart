import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/auth/auth_controller.dart';
import 'jellyfin_service.dart';

/// The Vixeo companion server's advertised capabilities, from `/Vixeo/Config`.
/// Every flag defaults off, so a plain Jellyfin server (no plugin) or an
/// unreachable one simply looks like a server that offers nothing extra.
class VixeoServerConfig {
  const VixeoServerConfig({
    this.present = false,
    this.version = '0.0.0',
    this.preferencesSync = false,
    this.liveSync = false,
    this.seerrProxy = false,
    this.ratingsProxy = false,
    this.seerrAttributeRequests = false,
    this.theme,
  });

  /// Whether the plugin actually answered. Distinguishes "server says no
  /// capabilities" from "no plugin / couldn't reach it".
  final bool present;
  final String version;
  final bool preferencesSync;
  final bool liveSync;
  final bool seerrProxy;
  final bool ratingsProxy;
  final bool seerrAttributeRequests;
  final Map<String, dynamic>? theme;

  static const absent = VixeoServerConfig();

  factory VixeoServerConfig.fromJson(Map<String, dynamic> json) {
    final caps = json['capabilities'];
    final capMap = caps is Map ? caps : const {};
    final seerr = json['seerr'];
    final seerrMap = seerr is Map ? seerr : const {};
    final theme = json['theme'];
    return VixeoServerConfig(
      present: true,
      version: json['version']?.toString() ?? '0.0.0',
      preferencesSync: capMap['preferencesSync'] == true,
      liveSync: capMap['liveSync'] == true,
      seerrProxy: capMap['seerrProxy'] == true,
      ratingsProxy: capMap['ratingsProxy'] == true,
      seerrAttributeRequests: seerrMap['attributeRequestsToUser'] == true,
      theme: theme is Map ? Map<String, dynamic>.from(theme) : null,
    );
  }
}

/// Fetches the companion server's discovery document. Reuses the active Jellyfin
/// session's base URL + token, so it's only meaningful once signed in.
class VixeoConfigService {
  VixeoConfigService(this._ref);

  final Ref _ref;

  JellyfinService get _jf => _ref.read(jellyfinServiceProvider);

  String? get baseUrl => _jf.baseUrl;

  Dio? _dio() {
    final base = _jf.baseUrl;
    final token = _jf.token;
    if (base == null || token == null) return null;
    return Dio(
      BaseOptions(
        baseUrl: base,
        headers: {'Authorization': 'MediaBrowser Token="$token"'},
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 8),
      ),
    );
  }

  /// Reads `/Vixeo/Config`. Any failure (no plugin, network, auth) resolves to
  /// [VixeoServerConfig.absent] rather than throwing, so callers can treat the
  /// companion server as strictly additive.
  Future<VixeoServerConfig> fetch() async {
    final dio = _dio();
    if (dio == null) return VixeoServerConfig.absent;
    try {
      final res = await dio.get<Map<String, dynamic>>('/Vixeo/Config');
      return VixeoServerConfig.fromJson(res.data ?? const {});
    } catch (_) {
      return VixeoServerConfig.absent;
    }
  }
}

final vixeoConfigServiceProvider = Provider<VixeoConfigService>(
  (ref) => VixeoConfigService(ref),
);

/// The companion server's capabilities for the current session, fetched once on
/// sign-in. Widgets and services read this to light up plugin-backed features.
final vixeoServerConfigProvider = FutureProvider<VixeoServerConfig>((
  ref,
) async {
  return ref.watch(vixeoConfigServiceProvider).fetch();
});
