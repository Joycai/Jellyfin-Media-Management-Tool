import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file/file.dart';
import 'package:file/local.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../utils/ids.dart';
import 'jellyfin_client.dart';
import 'jellyfin_models.dart';

enum JellyfinConnectionState {
  disconnected,
  connecting,
  connected,
  sessionExpired,
  error,
}

class JellyfinProbeResult {
  final String normalizedUrl;
  final JellyfinPublicSystemInfo systemInfo;
  final bool quickConnectEnabled;

  const JellyfinProbeResult({
    required this.normalizedUrl,
    required this.systemInfo,
    required this.quickConnectEnabled,
  });
}

/// Manages Jellyfin server credentials, persistent UUID `deviceId`, dual
/// authentication (Quick Connect + Username/Password), and playback prefs.
///
/// Persists to `<appSupport>/jellyfin_servers.json` independently from
/// `config.json` and `ai_profiles.json` so theme sliders never thrash tokens.
class JellyfinAuthService extends ChangeNotifier {
  static const int schemaVersion = 1;
  static const String storageFileName = 'jellyfin_servers.json';

  final FileSystem _fs;
  final Future<dynamic> Function()? _storageDirProvider;
  late final JellyfinClient client;

  String _deviceId = '';
  String? _activeServerId;
  List<JellyfinServerProfile> _servers = [];
  JellyfinPlaybackPrefs _playbackPrefs = const JellyfinPlaybackPrefs();
  JellyfinConnectionState _connectionState =
      JellyfinConnectionState.disconnected;
  JellyfinApiException? _lastError;
  bool _initialized = false;
  bool _disposed = false;
  int _sessionEpoch = 0;
  Future<void> _persistChain = Future<void>.value();

  JellyfinAuthService({
    http.Client? httpClient,
    FileSystem? fileSystem,
    this._storageDirProvider,
    String? deviceName,
  }) : _fs = fileSystem ?? const LocalFileSystem() {
    client = JellyfinClient(
      httpClient: httpClient,
      deviceIdProvider: () {
        if (_deviceId.isEmpty) _deviceId = _generateUuidV4();
        return _deviceId;
      },
      deviceName: deviceName,
    );
  }

  String get deviceId {
    if (_deviceId.isEmpty) _deviceId = _generateUuidV4();
    return _deviceId;
  }

  List<JellyfinServerProfile> get servers => List.unmodifiable(_servers);
  String? get activeServerId => _activeServerId;
  JellyfinPlaybackPrefs get playbackPrefs => _playbackPrefs;
  JellyfinConnectionState get connectionState => _connectionState;
  JellyfinApiException? get lastError => _lastError;
  bool get isInitialized => _initialized;

  JellyfinServerProfile? get activeServer {
    final targetId = _activeServerId;
    if (targetId == null) return null;
    for (final s in _servers) {
      if (s.id == targetId) return s;
    }
    return null;
  }

  bool get isAuthenticated =>
      _connectionState == JellyfinConnectionState.connected &&
      (activeServer?.hasToken ?? false);

  bool get hasSavedServer => activeServer != null;

  void _notifyIfAlive() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> init() async {
    try {
      final file = await _storageFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map<String, dynamic>) {
            _loadFromJson(decoded);
          }
        }
      }
    } catch (_) {
      // Unreadable credential file starts clean rather than blocking startup.
    }
    if (_disposed) return;
    if (_deviceId.isEmpty) {
      _deviceId = _generateUuidV4();
      await _persist();
    }
    if (_disposed) return;
    if (activeServer?.hasToken ?? false) {
      _connectionState = JellyfinConnectionState.connected;
    } else {
      _connectionState = JellyfinConnectionState.disconnected;
    }
    _initialized = true;
    _notifyIfAlive();
  }

  void _loadFromJson(Map<String, dynamic> json) {
    final savedDeviceId = (json['deviceId'] as String? ?? '').trim();
    if (savedDeviceId.isNotEmpty) {
      _deviceId = savedDeviceId;
    }
    _activeServerId = json['activeServerId'] as String?;
    final rawServers = (json['servers'] as List<dynamic>?) ?? const [];
    _servers = [
      for (final item in rawServers)
        if (item is Map<String, dynamic>) JellyfinServerProfile.fromJson(item),
    ];
    if (json['playback'] is Map<String, dynamic>) {
      _playbackPrefs = JellyfinPlaybackPrefs.fromJson(
        json['playback'] as Map<String, dynamic>,
      );
    }
  }

  /// Verifies the active server token via `GET /Users/Me`.
  Future<bool> validateActiveSession() async {
    if (_disposed) return false;
    final server = activeServer;
    final epoch = _sessionEpoch;
    if (server == null || !server.hasToken) {
      _connectionState = JellyfinConnectionState.disconnected;
      _notifyIfAlive();
      return false;
    }
    try {
      final user = await client.getCurrentUser(server);
      if (_disposed || epoch != _sessionEpoch) return false;
      _replaceServer(
        server.copyWith(
          userId: user.id.isNotEmpty ? user.id : server.userId,
          username: user.name.isNotEmpty ? user.name : server.username,
          lastConnectedAt: DateTime.now().toUtc(),
        ),
      );
      _connectionState = JellyfinConnectionState.connected;
      _lastError = null;
      await _persist();
      if (_disposed || epoch != _sessionEpoch) return false;
      _notifyIfAlive();
      return true;
    } on JellyfinApiException catch (e) {
      if (_disposed || epoch != _sessionEpoch) return false;
      if (e.kind == JellyfinErrorKind.unauthorized && e.statusCode != 403) {
        _connectionState = JellyfinConnectionState.sessionExpired;
        _lastError = e;
        _notifyIfAlive();
        return false;
      }
      _lastError = e;
      // Preserve connected state on transient offline checks only if explicitly
      // handled, otherwise mark error so user can retry.
      _connectionState = JellyfinConnectionState.error;
      _notifyIfAlive();
      return false;
    }
  }

  /// Probes `/System/Info/Public` and `/QuickConnect/Enabled`.
  Future<JellyfinProbeResult> probeServer(String rawUrl) async {
    final normalized = normalizeJellyfinBaseUrl(rawUrl);
    final info = await client.getPublicSystemInfo(normalized);
    final qc = await client.isQuickConnectEnabled(normalized);
    return JellyfinProbeResult(
      normalizedUrl: normalized,
      systemInfo: info,
      quickConnectEnabled: qc,
    );
  }

  Future<JellyfinQuickConnectState> initiateQuickConnect(String baseUrl) =>
      client.initiateQuickConnect(baseUrl);

  Future<JellyfinQuickConnectState> checkQuickConnect(
    String baseUrl,
    String secret,
  ) => client.checkQuickConnect(baseUrl, secret);

  Future<JellyfinServerProfile> completeQuickConnect({
    required JellyfinProbeResult probe,
    required String secret,
  }) async {
    final previousState = _connectionState;
    final epoch = _sessionEpoch;
    _connectionState = JellyfinConnectionState.connecting;
    _lastError = null;
    _notifyIfAlive();
    try {
      final auth = await client.authenticateWithQuickConnect(
        probe.normalizedUrl,
        secret,
      );
      return await _saveAuthResult(probe: probe, auth: auth);
    } on JellyfinApiException catch (e) {
      if (!_disposed && epoch == _sessionEpoch) {
        _connectionState = _restoreFailedAuthState(previousState);
        _lastError = e;
        _notifyIfAlive();
      }
      rethrow;
    }
  }

  Future<JellyfinServerProfile> loginWithPassword({
    required JellyfinProbeResult probe,
    required String username,
    required String password,
  }) async {
    final previousState = _connectionState;
    final epoch = _sessionEpoch;
    _connectionState = JellyfinConnectionState.connecting;
    _lastError = null;
    _notifyIfAlive();
    try {
      final auth = await client.authenticateByName(
        probe.normalizedUrl,
        username: username.trim(),
        password: password,
      );
      return await _saveAuthResult(probe: probe, auth: auth);
    } on JellyfinApiException catch (e) {
      if (!_disposed && epoch == _sessionEpoch) {
        _connectionState = _restoreFailedAuthState(previousState);
        _lastError = e;
        _notifyIfAlive();
      }
      rethrow;
    }
  }

  JellyfinConnectionState _restoreFailedAuthState(
    JellyfinConnectionState previousState,
  ) {
    if (previousState == JellyfinConnectionState.sessionExpired) {
      return JellyfinConnectionState.sessionExpired;
    }
    if (previousState == JellyfinConnectionState.connected &&
        (activeServer?.hasToken ?? false)) {
      return JellyfinConnectionState.connected;
    }
    return JellyfinConnectionState.error;
  }

  Future<JellyfinServerProfile> _saveAuthResult({
    required JellyfinProbeResult probe,
    required JellyfinAuthResult auth,
  }) async {
    if (auth.accessToken.isEmpty || auth.user.id.isEmpty) {
      throw const JellyfinApiException(JellyfinErrorKind.invalidResponse);
    }
    _sessionEpoch++;
    final existing = _findByServerIdentity(
      serverId: auth.serverId.isNotEmpty ? auth.serverId : probe.systemInfo.id,
      baseUrl: probe.normalizedUrl,
    );
    final profile = JellyfinServerProfile(
      id: existing?.id ?? 'srv_${newId()}',
      serverId: auth.serverId.isNotEmpty ? auth.serverId : probe.systemInfo.id,
      name: probe.systemInfo.serverName,
      baseUrl: probe.normalizedUrl,
      userId: auth.user.id,
      username: auth.user.name,
      accessToken: auth.accessToken,
      serverVersion: probe.systemInfo.version,
      lastConnectedAt: DateTime.now().toUtc(),
    );
    _replaceOrAddServer(profile);
    _activeServerId = profile.id;
    _connectionState = JellyfinConnectionState.connected;
    _lastError = null;
    await _persist();
    _notifyIfAlive();
    return profile;
  }

  Future<void> switchServer(String id) async {
    if (_disposed || _activeServerId == id) return;
    final found = _servers.where((s) => s.id == id).firstOrNull;
    if (found == null) return;
    final epoch = ++_sessionEpoch;
    _activeServerId = found.id;
    _lastError = null;
    _connectionState = found.hasToken
        ? JellyfinConnectionState.connected
        : JellyfinConnectionState.sessionExpired;
    await _persist();
    if (_disposed || epoch != _sessionEpoch) return;
    _notifyIfAlive();
    if (found.hasToken) {
      await validateActiveSession();
    }
  }

  Future<void> logoutActiveServer() async {
    if (_disposed) return;
    final server = activeServer;
    if (server == null) return;
    _sessionEpoch++;
    _replaceServer(server.copyWith(accessToken: ''));
    _activeServerId = null;
    _connectionState = JellyfinConnectionState.disconnected;
    _lastError = null;
    if (server.hasToken) {
      unawaited(client.logout(server));
    }
    await _persist();
    _notifyIfAlive();
  }

  Future<void> removeServer(String id) async {
    if (_disposed) return;
    final target = _servers.where((s) => s.id == id).firstOrNull;
    if (target == null) return;
    _sessionEpoch++;
    if (target.hasToken) {
      unawaited(client.logout(target));
    }
    _servers.removeWhere((s) => s.id == id);
    if (_activeServerId == id) {
      _activeServerId = _servers.firstOrNull?.id;
      final next = activeServer;
      _connectionState = next == null
          ? JellyfinConnectionState.disconnected
          : (next.hasToken
                ? JellyfinConnectionState.connected
                : JellyfinConnectionState.sessionExpired);
    }
    await _persist();
    _notifyIfAlive();
  }

  Future<void> updatePlaybackPrefs(JellyfinPlaybackPrefs prefs) async {
    if (_disposed || _playbackPrefs == prefs) return;
    _playbackPrefs = prefs;
    await _persist();
    _notifyIfAlive();
  }

  JellyfinServerProfile? _findByServerIdentity({
    required String serverId,
    required String baseUrl,
  }) {
    for (final s in _servers) {
      if (serverId.isNotEmpty && s.serverId == serverId) return s;
      if (s.baseUrl == baseUrl) return s;
    }
    return null;
  }

  void _replaceServer(JellyfinServerProfile updated) {
    final idx = _servers.indexWhere((s) => s.id == updated.id);
    if (idx >= 0) {
      _servers[idx] = updated;
    }
  }

  void _replaceOrAddServer(JellyfinServerProfile profile) {
    final idx = _servers.indexWhere((s) => s.id == profile.id);
    if (idx >= 0) {
      _servers[idx] = profile;
    } else {
      _servers.add(profile);
    }
  }

  Future<File> _storageFile() async {
    final path = _storageDirProvider != null
        ? (await _storageDirProvider()).path as String
        : (await getApplicationSupportDirectory()).path;
    final dir = _fs.directory(path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return _fs.file(_fs.path.join(dir.path, storageFileName));
  }

  Future<void> _persist() {
    final payload = {
      'v': schemaVersion,
      'deviceId': deviceId,
      'activeServerId': _activeServerId,
      'servers': [for (final s in _servers) s.toJson()],
      'playback': _playbackPrefs.toJson(),
    };
    final encoded = const JsonEncoder.withIndent('  ').convert(payload);
    _persistChain = _persistChain.then((_) async {
      try {
        final file = await _storageFile();
        await file.writeAsString(encoded);
      } catch (_) {
        // Storage write errors should not crash UI callbacks.
      }
    });
    return _persistChain;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionEpoch++;
    client.close();
    super.dispose();
  }

  static String _generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }
}
