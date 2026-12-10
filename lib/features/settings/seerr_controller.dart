import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// User-entered Seerr connection settings, persisted
/// across launches. Auth is a single global API key — there's no per-profile
/// linking between the Jellyfin session and Seerr.
class SeerrConfig {
  const SeerrConfig({this.baseUrl = '', this.apiKey = ''});

  final String baseUrl;
  final String apiKey;

  bool get isConfigured => baseUrl.isNotEmpty && apiKey.isNotEmpty;

  SeerrConfig copyWith({String? baseUrl, String? apiKey}) => SeerrConfig(
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
  );
}

class SeerrController extends Notifier<SeerrConfig> {
  static const _kUrl = 'seerr_url';
  static const _kApiKey = 'seerr_api_key';

  @override
  SeerrConfig build() {
    _load();
    return const SeerrConfig();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = SeerrConfig(
      baseUrl: prefs.getString(_kUrl) ?? '',
      apiKey: prefs.getString(_kApiKey) ?? '',
    );
  }

  Future<void> save({required String baseUrl, required String apiKey}) async {
    final normalized = _normalize(baseUrl);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kUrl, normalized);
    await prefs.setString(_kApiKey, apiKey.trim());
    state = SeerrConfig(baseUrl: normalized, apiKey: apiKey.trim());
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kUrl);
    await prefs.remove(_kApiKey);
    state = const SeerrConfig();
  }

  static String _normalize(String url) {
    var u = url.trim();
    if (u.endsWith('/')) u = u.substring(0, u.length - 1);
    if (u.isNotEmpty && !u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'http://$u';
    }
    return u;
  }
}

final seerrConfigProvider = NotifierProvider<SeerrController, SeerrConfig>(
  SeerrController.new,
);
