import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:jellyfin_media_management_tool/services/jellyfin/jellyfin_stream_proxy.dart';

void main() {
  test('wraps matching origin URLs, rejects wrong nonce/method, forwards headers & Range, and rewrites HLS manifests', () async {
    String? receivedToken;
    String? receivedRange;

    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));

    upstream.listen((req) async {
      receivedToken = req.headers.value('X-Emby-Token');
      receivedRange = req.headers.value(HttpHeaders.rangeHeader);

      if (req.uri.path == '/Videos/item1/master.m3u8') {
        final origin = 'http://127.0.0.1:${upstream.port}';
        final manifest = [
          '#EXTM3U',
          '#EXT-X-MAP:URI="/Videos/item1/init.mp4"',
          '#EXT-X-STREAM-INF:BANDWIDTH=8000000',
          '/Videos/item1/main.m3u8?PlaySessionId=ps1',
          '$origin/Videos/item1/alt.m3u8?PlaySessionId=ps1',
          'hls1/main/0.ts?PlaySessionId=ps1',
        ].join('\n');
        req.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        req.response.write(manifest);
        await req.response.close();
        return;
      }

      if (req.uri.path == '/Videos/item1/segment.ts') {
        final payload = Uint8List.fromList([0, 1, 2, 3, 4, 5, 6, 7]);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes 2-5/8');
        final slice = payload.sublist(2, 6);
        req.response.contentLength = slice.length;
        req.response.add(slice);
        await req.response.close();
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${upstream.port}';
    final proxy = JellyfinStreamProxy(
      baseUrl: baseUrl,
      accessToken: 'secret-token',
    );
    await proxy.start();
    addTearDown(proxy.close);

    expect(proxy.isRunning, isTrue);
    expect(proxy.runsInBackgroundIsolate, isTrue);
    final wrappedPlaylist = proxy.wrapUrl(
      '$baseUrl/Videos/item1/master.m3u8?ApiKey=secret-token',
    );
    expect(wrappedPlaylist, startsWith('http://127.0.0.1:${proxy.port}/'));
    expect(
      wrappedPlaylist,
      contains('/Videos/item1/master.m3u8?ApiKey=secret-token'),
    );

    // Third-party host URLs must never be wrapped.
    const externalUrl = 'https://evil.example/secret.m3u8';
    expect(proxy.wrapUrl(externalUrl), externalUrl);

    // Wrong nonce -> 403 Forbidden.
    final wrongNonceRes = await http.get(
      Uri.parse(
        'http://127.0.0.1:${proxy.port}/wrongnonce/Videos/item1/master.m3u8',
      ),
    );
    expect(wrongNonceRes.statusCode, HttpStatus.forbidden);

    // Unsupported method -> 405 Method Not Allowed.
    final postRes = await http.post(Uri.parse(wrappedPlaylist));
    expect(postRes.statusCode, HttpStatus.methodNotAllowed);

    // Valid playlist request -> injects X-Emby-Token and rewrites URLs cleanly.
    final playlistRes = await http.get(Uri.parse(wrappedPlaylist));
    expect(playlistRes.statusCode, HttpStatus.ok);
    expect(receivedToken, 'secret-token');

    final proxyOrigin = Uri.parse(wrappedPlaylist);
    final nonce = proxyOrigin.pathSegments.first;
    final lines = playlistRes.body.split('\n');
    expect(lines[1], '#EXT-X-MAP:URI="/$nonce/Videos/item1/init.mp4"');
    expect(lines[3], '/$nonce/Videos/item1/main.m3u8?PlaySessionId=ps1');
    expect(
      lines[4],
      'http://127.0.0.1:${proxy.port}/$nonce/Videos/item1/alt.m3u8?PlaySessionId=ps1',
    );
    expect(lines[5], 'hls1/main/0.ts?PlaySessionId=ps1');

    // Valid segment request with Range header -> preserves 206, Content-Range, bytes.
    final wrappedSegment = proxy.wrapUrl('$baseUrl/Videos/item1/segment.ts');
    final segmentRes = await http.get(
      Uri.parse(wrappedSegment),
      headers: {HttpHeaders.rangeHeader: 'bytes=2-5'},
    );
    expect(segmentRes.statusCode, HttpStatus.partialContent);
    expect(receivedRange, 'bytes=2-5');
    expect(segmentRes.headers[HttpHeaders.contentRangeHeader], 'bytes 2-5/8');
    expect(segmentRes.bodyBytes, [2, 3, 4, 5]);

    await proxy.close();
    expect(proxy.isRunning, isFalse);
  });

  test('blocks cross-origin redirects, preserves percent-encoding in wrapUrl, and rewrites IPv6 origins', () async {
    String? leakedTokenOnEvil;
    final evilServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => evilServer.close(force: true));
    evilServer.listen((req) async {
      leakedTokenOnEvil = req.headers.value('X-Emby-Token');
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
    });

    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));
    upstream.listen((req) async {
      if (req.uri.path == '/redirect-evil') {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${evilServer.port}/steal',
        );
        await req.response.close();
        return;
      }
      if (req.uri.path == '/redirect-same') {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(HttpHeaders.locationHeader, '/target');
        await req.response.close();
        return;
      }
      req.response.write('ok');
      await req.response.close();
    });

    final baseUrl = 'http://127.0.0.1:${upstream.port}';
    final proxy = JellyfinStreamProxy(
      baseUrl: baseUrl,
      accessToken: 'top-secret',
      useBackgroundIsolate: false,
    );
    await Future.wait([proxy.start(), proxy.start()]);
    addTearDown(proxy.close);

    final evilRes = await http.get(
      Uri.parse(proxy.wrapUrl('$baseUrl/redirect-evil')),
    );
    expect(evilRes.statusCode, HttpStatus.badGateway);
    expect(leakedTokenOnEvil, isNull);

    final sameRes = await http.get(
      Uri.parse(proxy.wrapUrl('$baseUrl/redirect-same')),
    );
    expect(sameRes.statusCode, HttpStatus.ok);
    expect(sameRes.body, 'ok');

    final wrappedEncoded = proxy.wrapUrl(
      '$baseUrl/Videos/My%20Movie%20File.mkv?Static=true',
    );
    expect(wrappedEncoded, contains('/Videos/My%20Movie%20File.mkv'));

    final ipv6Rewritten = JellyfinStreamProxy.rewritePlaylistUrls(
      'https://[::1]:8920/Videos/1/seg.ts\n/Videos/1/sub.m3u8',
      upstreamOriginPrefix: 'https://[::1]:8920',
      proxyPrefix: 'http://127.0.0.1:9999/n1',
      nonce: 'n1',
    );
    expect(
      ipv6Rewritten,
      'http://127.0.0.1:9999/n1/Videos/1/seg.ts\n/n1/Videos/1/sub.m3u8',
    );
  });
}
