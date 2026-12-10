import 'dart:convert';

/// A persisted, authenticated user session. Tokens are saved per-user so a
/// profile only needs its password entered once.
class Account {
  const Account({
    required this.serverUrl,
    required this.userId,
    required this.username,
    required this.token,
    this.primaryImageTag,
  });

  final String serverUrl;
  final String userId;
  final String username;
  final String token;
  final String? primaryImageTag;

  Account copyWith({String? token, String? primaryImageTag}) => Account(
    serverUrl: serverUrl,
    userId: userId,
    username: username,
    token: token ?? this.token,
    primaryImageTag: primaryImageTag ?? this.primaryImageTag,
  );

  Map<String, dynamic> toJson() => {
    'serverUrl': serverUrl,
    'userId': userId,
    'username': username,
    'token': token,
    'primaryImageTag': primaryImageTag,
  };

  factory Account.fromJson(Map<String, dynamic> json) => Account(
    serverUrl: json['serverUrl'] as String,
    userId: json['userId'] as String,
    username: json['username'] as String,
    token: json['token'] as String,
    primaryImageTag: json['primaryImageTag'] as String?,
  );

  static String encodeList(List<Account> accounts) =>
      jsonEncode(accounts.map((a) => a.toJson()).toList());

  static List<Account> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => Account.fromJson(e as Map<String, dynamic>))
        .toList();
  }
}
