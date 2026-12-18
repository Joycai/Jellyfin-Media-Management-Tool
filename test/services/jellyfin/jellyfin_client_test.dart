import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_client.dart';
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_models.dart';

void main() {
  test(
    'normalizeJellyfinBaseUrl validates scheme and trims trailing slashes',
    () {
      expect(
        normalizeJellyfinBaseUrl('https://jf.example.com:8920///'),
        'https://jf.example.com:8920',
      );
      expect(
        normalizeJellyfinBaseUrl('192.168.1.50:8096/jellyfin/'),
        'http://192.168.1.50:8096/jellyfin',
      );
      expect(
        normalizeJellyfinBaseUrl('https://jf.example.com/web/?foo=bar#home'),
        'https://jf.example.com/web',
      );
      expect(
        normalizeJellyfinBaseUrl('http://[::1]:8096/'),
        'http://[::1]:8096',
      );
      expect(
        () => normalizeJellyfinBaseUrl('ftp://invalid'),
        throwsA(
          isA<JellyfinApiException>().having(
            (e) => e.kind,
            'kind',
            JellyfinErrorKind.invalidUrl,
          ),
        ),
      );
    },
  );

  test(
    'client injects MediaBrowser Authorization header and parses auth',
    () async {
      String? capturedAuth;
      String? capturedUrl;

      final mock = MockClient((req) async {
        capturedAuth = req.headers['Authorization'];
        capturedUrl = req.url.toString();
        if (req.url.path == '/System/Info/Public') {
          return http.Response(
            jsonEncode({
              'Id': 'srv-guid',
              'ServerName': 'Studio NAS',
              'Version': '10.10.3',
            }),
            200,
          );
        }
        if (req.url.path == '/Users/AuthenticateByName') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          expect(body['Username'], 'alice');
          expect(body['Pw'], 'secret');
          return http.Response(
            jsonEncode({
              'AccessToken': 'tok-123',
              'ServerId': 'srv-guid',
              'User': {'Id': 'u-1', 'Name': 'alice'},
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final client = JellyfinClient(
        httpClient: mock,
        deviceIdProvider: () => 'dev-uuid-1',
        deviceName: 'WindowsTest',
      );

      final info = await client.getPublicSystemInfo('http://nas:8096/');
      expect(info.serverName, 'Studio NAS');
      expect(capturedUrl, 'http://nas:8096/System/Info/Public');
      expect(capturedAuth, contains('DeviceId="dev-uuid-1"'));
      expect(capturedAuth, contains('Device="WindowsTest"'));

      final auth = await client.authenticateByName(
        'http://nas:8096',
        username: 'alice',
        password: 'secret',
      );
      expect(auth.accessToken, 'tok-123');
      expect(auth.user.id, 'u-1');
    },
  );

  test(
    'client maps 401 errors without leaking URL or token in exception',
    () async {
      final mock = MockClient((_) async => http.Response('Unauthorized', 401));
      final client = JellyfinClient(
        httpClient: mock,
        deviceIdProvider: () => 'dev-1',
      );
      const server = JellyfinServerProfile(
        id: 'srv-1',
        serverId: 'g-1',
        name: 'NAS',
        baseUrl: 'https://secret.internal:8920',
        userId: 'u-1',
        username: 'reine',
        accessToken: 'super-secret-token',
      );

      try {
        await client.getCurrentUser(server);
        fail('Expected JellyfinApiException');
      } on JellyfinApiException catch (e) {
        expect(e.kind, JellyfinErrorKind.unauthorized);
        expect(e.toString(), isNot(contains('super-secret-token')));
        expect(e.toString(), isNot(contains('secret.internal')));
      }
    },
  );

  test(
    'isQuickConnectEnabled returns false on non-JSON 200 HTML response',
    () async {
      final mock = MockClient(
        (_) async => http.Response('<html>Bad Gateway Page</html>', 200),
      );
      final client = JellyfinClient(
        httpClient: mock,
        deviceIdProvider: () => 'dev-1',
      );
      expect(
        await client.isQuickConnectEnabled('http://localhost:8096'),
        isFalse,
      );
    },
  );
}
