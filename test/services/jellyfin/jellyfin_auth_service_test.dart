import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_auth_service.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jf_auth_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'persists persistent deviceId, Quick Connect auth, and playback prefs',
    () async {
      final mock = MockClient((req) async {
        switch (req.url.path) {
          case '/System/Info/Public':
            return http.Response(
              jsonEncode({
                'Id': 'srv-guid',
                'ServerName': 'Living Room',
                'Version': '10.10.3',
              }),
              200,
            );
          case '/QuickConnect/Enabled':
            return http.Response('true', 200);
          case '/QuickConnect/Initiate':
            return http.Response(
              jsonEncode({
                'Secret': 'sec-999',
                'Code': '482910',
                'Authenticated': false,
              }),
              200,
            );
          case '/QuickConnect/Connect':
            return http.Response(
              jsonEncode({
                'Secret': 'sec-999',
                'Code': '482910',
                'Authenticated': true,
              }),
              200,
            );
          case '/Users/AuthenticateWithQuickConnect':
            return http.Response(
              jsonEncode({
                'AccessToken': 'qc-token-abc',
                'ServerId': 'srv-guid',
                'User': {'Id': 'u-99', 'Name': 'joy'},
              }),
              200,
            );
          case '/Users/Me':
            return http.Response(
              jsonEncode({'Id': 'u-99', 'Name': 'joy'}),
              200,
            );
          case '/Sessions/Logout':
            return http.Response('', 204);
        }
        return http.Response('Not found', 404);
      });

      final auth = JellyfinAuthService(
        httpClient: mock,
        storageDirProvider: () async => tempDir,
        deviceName: 'TestHost',
      );
      await auth.init();
      final firstDeviceId = auth.deviceId;
      expect(firstDeviceId, isNotEmpty);

      final probe = await auth.probeServer('http://127.0.0.1:8096');
      expect(probe.quickConnectEnabled, isTrue);

      final qcInit = await auth.initiateQuickConnect(probe.normalizedUrl);
      expect(qcInit.code, '482910');

      final qcChecked = await auth.checkQuickConnect(
        probe.normalizedUrl,
        qcInit.secret,
      );
      expect(qcChecked.authenticated, isTrue);

      final profile = await auth.completeQuickConnect(
        probe: probe,
        secret: qcInit.secret,
      );
      expect(profile.accessToken, 'qc-token-abc');
      expect(auth.isAuthenticated, isTrue);

      await auth.updatePlaybackPrefs(
        const JellyfinPlaybackPrefs(
          maxStreamingBitrate: 8000000,
          autoPlayNextPart: false,
        ),
      );

      // Reload from disk and ensure UUID & token survived.
      final reloaded = JellyfinAuthService(
        httpClient: mock,
        storageDirProvider: () async => tempDir,
        deviceName: 'TestHost',
      );
      await reloaded.init();
      expect(reloaded.deviceId, firstDeviceId);
      expect(reloaded.activeServer?.accessToken, 'qc-token-abc');
      expect(reloaded.playbackPrefs.maxStreamingBitrate, 8000000);
      expect(reloaded.playbackPrefs.autoPlayNextPart, isFalse);

      expect(await reloaded.validateActiveSession(), isTrue);

      await reloaded.logoutActiveServer();
      expect(reloaded.isAuthenticated, isFalse);
      expect(reloaded.connectionState, JellyfinConnectionState.disconnected);
    },
  );

  test('validateActiveSession transitions to sessionExpired on 401', () async {
    var rejectMe = false;
    final mock = MockClient((req) async {
      if (req.url.path == '/System/Info/Public') {
        return http.Response(
          jsonEncode({'Id': 's1', 'ServerName': 'Home', 'Version': '10.9.0'}),
          200,
        );
      }
      if (req.url.path == '/QuickConnect/Enabled') {
        return http.Response('false', 200);
      }
      if (req.url.path == '/Users/AuthenticateByName') {
        return http.Response(
          jsonEncode({
            'AccessToken': 'tok',
            'ServerId': 's1',
            'User': {'Id': 'u1', 'Name': 'reine'},
          }),
          200,
        );
      }
      if (req.url.path == '/Users/Me') {
        return rejectMe
            ? http.Response('Expired', 401)
            : http.Response(jsonEncode({'Id': 'u1', 'Name': 'reine'}), 200);
      }
      return http.Response('Not found', 404);
    });

    final auth = JellyfinAuthService(
      httpClient: mock,
      storageDirProvider: () async => tempDir,
    );
    await auth.init();
    final probe = await auth.probeServer('http://localhost:8096');
    await auth.loginWithPassword(
      probe: probe,
      username: 'reine',
      password: 'pw',
    );

    rejectMe = true;
    final ok = await auth.validateActiveSession();
    expect(ok, isFalse);
    expect(auth.connectionState, JellyfinConnectionState.sessionExpired);
    expect(auth.activeServer?.baseUrl, 'http://localhost:8096');
  });
}
