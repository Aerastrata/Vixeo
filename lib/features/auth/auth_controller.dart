import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:jellyfin_dart/jellyfin_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/jellyfin_service.dart';
import 'account.dart';

final jellyfinServiceProvider = Provider<JellyfinService>((ref) {
  return JellyfinService();
});

enum AuthStatus {
  /// Restoring saved state on startup.
  loading,

  /// No server configured yet — ask for an address.
  needsServer,

  /// Server is connected; show the "who's watching" profile grid.
  selectingProfile,

  /// A profile session is active.
  authenticated,
}

/// One entry in the profile grid: either a saved (token-backed) account or a
/// public user from the server that still needs a first-time password.
class Profile {
  const Profile({
    required this.userId,
    required this.username,
    this.hasSession = false,
    this.requiresPassword = true,
  });

  final String userId;
  final String username;
  final bool hasSession;
  final bool requiresPassword;
}

class AuthState {
  const AuthState({
    this.status = AuthStatus.loading,
    this.serverUrl,
    this.profiles = const [],
    this.activeUsername,
    this.busyUserId,
    this.quickConnectCode,
    this.error,
  });

  final AuthStatus status;
  final String? serverUrl;
  final List<Profile> profiles;
  final String? activeUsername;

  /// User id whose tile is currently authenticating (for a per-tile spinner).
  final String? busyUserId;

  /// The code to enter on an already-signed-in client while a Quick Connect
  /// session is pending; null when no session is active.
  final String? quickConnectCode;
  final String? error;

  AuthState copyWith({
    AuthStatus? status,
    String? serverUrl,
    List<Profile>? profiles,
    String? activeUsername,
    String? busyUserId,
    String? quickConnectCode,
    String? error,
  }) {
    return AuthState(
      status: status ?? this.status,
      serverUrl: serverUrl ?? this.serverUrl,
      profiles: profiles ?? this.profiles,
      activeUsername: activeUsername ?? this.activeUsername,
      busyUserId: busyUserId,
      quickConnectCode: quickConnectCode,
      error: error,
    );
  }
}

class AuthController extends Notifier<AuthState> {
  static const _kServer = 'server_url';
  static const _kDeviceId = 'device_id';
  static const _kAccounts = 'accounts';

  String _deviceId = '';
  List<Account> _accounts = [];

  /// Secret of the in-flight Quick Connect session; also acts as a cancel
  /// token — clearing it stops the poll loop.
  String? _quickConnectSecret;
  bool _quickConnectPolling = false;

  @override
  AuthState build() => const AuthState();

  JellyfinService get _service => ref.read(jellyfinServiceProvider);

  /// Restore saved state on app start: load accounts, connect to the last
  /// server, and present the profile grid.
  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString(_kDeviceId) ?? _generateDeviceId();
    await prefs.setString(_kDeviceId, _deviceId);
    _accounts = Account.decodeList(prefs.getString(_kAccounts));

    final server = prefs.getString(_kServer);
    if (server == null) {
      state = state.copyWith(status: AuthStatus.needsServer);
      return;
    }
    try {
      await _connectAndListProfiles(server);
    } catch (e) {
      // The saved server is gone, moved, or off. Land on the connect screen
      // with the reason rather than leaving the app sitting on its splash: this
      // path never threw before the reachability check was added, so nothing
      // was catching it, and an unreachable saved server hung the app at launch
      // with no way forward.
      state = state.copyWith(
        status: AuthStatus.needsServer,
        error: _readableError(e),
      );
    }
  }

  /// Set/confirm the server address, then show its profiles.
  Future<void> setServer(String serverUrl) async {
    state = state.copyWith(status: AuthStatus.loading, error: null);
    try {
      await _connectAndListProfiles(serverUrl, persist: true);
    } catch (e) {
      state = state.copyWith(
        status: AuthStatus.needsServer,
        error: _readableError(e),
      );
    }
  }

  Future<void> _connectAndListProfiles(
    String serverUrl, {
    bool persist = false,
  }) async {
    _service.connect(baseUrl: serverUrl, deviceId: _deviceId);
    final resolved = _service.baseUrl!;

    // Prove the server is actually there before going any further. This used to
    // be skipped entirely: the only network call was getPublicUsers(), whose
    // failure was swallowed as "public users may be disabled", so an
    // unreachable host, a typo or a wrong port all sailed through to the
    // profile picker with an empty list — indistinguishable from a server that
    // simply hides its users, and impossible to recover from without knowing to
    // go back. A throw here keeps us on the connect screen with a real error.
    await _service.verifyServer();

    // Only persist once it's known good, so a bad address isn't what the app
    // reconnects to on next launch.
    if (persist) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kServer, resolved);
    }

    List<UserDto> publicUsers = const [];
    try {
      publicUsers = await _service.getPublicUsers();
    } catch (_) {
      // Now genuinely just "public users are disabled" — the server itself has
      // already answered, so an empty list here is a real server setting rather
      // than a connection that never happened.
    }

    state = state.copyWith(
      status: AuthStatus.selectingProfile,
      serverUrl: resolved,
      profiles: _mergeProfiles(resolved, publicUsers),
      error: null,
    );
  }

  /// Combine saved accounts (already authed) with the server's public users.
  List<Profile> _mergeProfiles(String serverUrl, List<UserDto> publicUsers) {
    final publicById = <String, UserDto>{
      for (final u in publicUsers)
        if (u.id != null) u.id!: u,
    };

    final result = <Profile>[];
    final seen = <String>{};

    for (final a in _accounts.where((a) => a.serverUrl == serverUrl)) {
      final pub = publicById[a.userId];
      result.add(
        Profile(
          userId: a.userId,
          username: a.username,
          hasSession: true,
          requiresPassword: pub?.hasPassword ?? false,
        ),
      );
      seen.add(a.userId);
    }

    for (final u in publicUsers) {
      final id = u.id;
      if (id == null || seen.contains(id)) continue;
      result.add(
        Profile(
          userId: id,
          username: u.name ?? id,
          requiresPassword: u.hasPassword ?? true,
        ),
      );
    }

    return result;
  }

  /// Tap a profile. If it already has a saved session, go straight in.
  /// Otherwise the UI should collect a password and call [authenticate].
  Future<void> selectProfile(Profile profile) async {
    if (!profile.hasSession) return;
    final account = _accounts.firstWhere(
      (a) => a.userId == profile.userId && a.serverUrl == state.serverUrl,
    );
    _service.restoreSession(
      baseUrl: account.serverUrl,
      deviceId: _deviceId,
      token: account.token,
      userId: account.userId,
    );
    state = state.copyWith(
      status: AuthStatus.authenticated,
      activeUsername: account.username,
    );
  }

  /// First-time auth for a profile (or a manually typed username).
  Future<void> authenticate({
    required String username,
    required String password,
  }) async {
    String? pendingUserId;
    for (final p in state.profiles) {
      if (p.username.toLowerCase() == username.toLowerCase()) {
        pendingUserId = p.userId;
        break;
      }
    }
    state = state.copyWith(busyUserId: pendingUserId, error: null);
    try {
      final result = await _service.login(username, password);
      final user = result.user;
      final account = Account(
        serverUrl: _service.baseUrl!,
        userId: _service.userId!,
        username: username,
        token: _service.token!,
        primaryImageTag: user?.primaryImageTag,
      );
      await _saveAccount(account);
      state = state.copyWith(
        status: AuthStatus.authenticated,
        activeUsername: username,
        busyUserId: null,
        error: null,
      );
    } catch (e) {
      state = state.copyWith(busyUserId: null, error: _readableError(e));
    }
  }

  /// Begin a Quick Connect session and start polling for approval. The code to
  /// show the user lands in [AuthState.quickConnectCode].
  Future<void> startQuickConnect() async {
    cancelQuickConnect();
    state = state.copyWith(error: null);
    try {
      final result = await _service.initiateQuickConnect();
      _quickConnectSecret = result.secret;
      state = state.copyWith(quickConnectCode: result.code);
      unawaited(_pollQuickConnect());
    } catch (e) {
      _quickConnectSecret = null;
      state = state.copyWith(error: _readableError(e));
    }
  }

  /// Stop a pending Quick Connect session (user dismissed the dialog).
  void cancelQuickConnect() {
    _quickConnectSecret = null;
    state = state.copyWith(quickConnectCode: null);
  }

  Future<void> _pollQuickConnect() async {
    if (_quickConnectPolling) return;
    _quickConnectPolling = true;
    try {
      final secret = _quickConnectSecret;
      while (secret != null && _quickConnectSecret == secret) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (_quickConnectSecret != secret) return; // cancelled
        final qcState = await _service.getQuickConnectState(secret);
        if (qcState.authenticated != true) continue;

        final result = await _service.authenticateWithQuickConnect(secret);
        final user = result.user;
        final account = Account(
          serverUrl: _service.baseUrl!,
          userId: _service.userId!,
          username: user?.name ?? 'User',
          token: _service.token!,
          primaryImageTag: user?.primaryImageTag,
        );
        await _saveAccount(account);
        _quickConnectSecret = null;
        state = state.copyWith(
          status: AuthStatus.authenticated,
          activeUsername: account.username,
          quickConnectCode: null,
        );
        return;
      }
    } catch (e) {
      _quickConnectSecret = null;
      state = state.copyWith(error: _readableError(e), quickConnectCode: null);
    } finally {
      _quickConnectPolling = false;
    }
  }

  /// Return to the profile grid without dropping any saved sessions.
  Future<void> switchProfile() async {
    _service.logout();
    final server = state.serverUrl;
    if (server != null) {
      await _connectAndListProfiles(server);
    } else {
      state = state.copyWith(status: AuthStatus.needsServer);
    }
  }

  /// Forget a saved session (requires re-entering the password next time).
  Future<void> removeAccount(String userId) async {
    _accounts.removeWhere(
      (a) => a.userId == userId && a.serverUrl == state.serverUrl,
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kAccounts, Account.encodeList(_accounts));
    final server = state.serverUrl;
    if (server != null) await _connectAndListProfiles(server);
  }

  /// Change to a different server entirely.
  Future<void> changeServer() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kServer);
    state = state.copyWith(status: AuthStatus.needsServer, error: null);
  }

  Future<void> _saveAccount(Account account) async {
    _accounts.removeWhere(
      (a) => a.userId == account.userId && a.serverUrl == account.serverUrl,
    );
    _accounts.add(account);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kAccounts, Account.encodeList(_accounts));
  }

  String _generateDeviceId() {
    final rand = Random.secure();
    final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _readableError(Object e) {
    final msg = e.toString();
    final lower = msg.toLowerCase();
    if (msg.contains('401')) return 'Invalid username or password';
    if (lower.contains('timeout')) {
      return 'The server took too long to respond. Check your connection '
          'and try again.';
    }
    if (lower.contains('socketexception') ||
        lower.contains('connection') ||
        lower.contains('failed host lookup')) {
      return 'Could not reach the server. Check the address.';
    }
    // Something answered, but it isn't Jellyfin — a router page, the wrong
    // port, a reverse proxy pointed elsewhere. Worth saying plainly, because
    // "could not reach" would send you looking for a network fault that isn't
    // there.
    if (lower.contains('not a jellyfin server') || msg.contains('404')) {
      return 'That address answered, but it is not a Jellyfin server. '
          'Check the port.';
    }
    // Never surface a raw multi-line exception dump to the user.
    return 'Something went wrong. Please try again.';
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
