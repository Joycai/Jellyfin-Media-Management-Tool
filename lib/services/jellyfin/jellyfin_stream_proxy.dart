import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;

import 'jellyfin_playback_controller.dart' show sanitizePlaybackError;

/// Loopback HTTP proxy backed by `dart:io` [HttpClient] (BoringSSL) for a single
/// Jellyfin server origin.
///
/// Bundled Windows `libmpv` builds can fail TLS 1.3 handshakes with modern
/// reverse proxies (such as Synology DSM Nginx) while Dart's [HttpClient]
/// connects cleanly using the OS trust store. This proxy binds `127.0.0.1:0`,
/// locks requests to a per-session random nonce and the configured upstream
/// origin, forwards `Range` and `X-Emby-Token`, and rewrites HLS `.m3u8`
/// playlist URLs so sub-playlists, segments, and encryption keys stay on the
/// loopback channel.
class JellyfinStreamProxy {
  static const List<String> _forwardedRequestHeaders = [
    HttpHeaders.rangeHeader,
    HttpHeaders.ifRangeHeader,
    HttpHeaders.ifModifiedSinceHeader,
    HttpHeaders.ifNoneMatchHeader,
    HttpHeaders.acceptHeader,
  ];

  static const List<String> _forwardedResponseHeaders = [
    HttpHeaders.contentTypeHeader,
    HttpHeaders.acceptRangesHeader,
    HttpHeaders.contentRangeHeader,
    HttpHeaders.cacheControlHeader,
    HttpHeaders.etagHeader,
    HttpHeaders.lastModifiedHeader,
  ];

  final Uri _upstreamOrigin;
  final String _accessToken;
  final HttpClient _client;
  final bool _ownsClient;
  final String _nonce;

  HttpServer? _server;
  bool _closed = false;

  JellyfinStreamProxy({
    required String baseUrl,
    required this._accessToken,
    HttpClient? httpClient,
  }) : _upstreamOrigin = _parseOrigin(baseUrl),
       _client = (httpClient ?? HttpClient())..autoUncompress = false,
       _ownsClient = httpClient == null,
       _nonce = _generateNonce();

  static Uri _parseOrigin(String baseUrl) {
    final uri = Uri.parse(baseUrl.trim());
    return Uri(
      scheme: uri.scheme.toLowerCase(),
      host: uri.host,
      port: uri.port,
    );
  }

  static String _generateNonce() {
    final rng = Random.secure();
    final buf = StringBuffer();
    for (var i = 0; i < 16; i++) {
      buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }

  bool get isRunning => _server != null && !_closed;

  int? get port => _server?.port;

  String get _upstreamPrefix {
    final isDefaultPort =
        (_upstreamOrigin.scheme == 'https' && _upstreamOrigin.port == 443) ||
        (_upstreamOrigin.scheme == 'http' && _upstreamOrigin.port == 80);
    return isDefaultPort
        ? '${_upstreamOrigin.scheme}://${_upstreamOrigin.host}'
        : '${_upstreamOrigin.scheme}://${_upstreamOrigin.host}:${_upstreamOrigin.port}';
  }

  String? get _explicitPortOriginPrefix {
    final isDefaultPort =
        (_upstreamOrigin.scheme == 'https' && _upstreamOrigin.port == 443) ||
        (_upstreamOrigin.scheme == 'http' && _upstreamOrigin.port == 80);
    return isDefaultPort
        ? '${_upstreamOrigin.scheme}://${_upstreamOrigin.host}:${_upstreamOrigin.port}'
        : null;
  }

  /// Starts listening on `127.0.0.1:0`. Calling multiple times is a no-op.
  Future<void> start() async {
    if (_closed || _server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen(
      (req) => unawaited(_handleRequest(req)),
      onError: (Object error, StackTrace _) {
        if (kDebugMode) {
          debugPrint(
            '[jellyfin_proxy] server error: ${sanitizePlaybackError('$error')}',
          );
        }
      },
    );
  }

  /// Wraps [upstreamUrl] into `http://127.0.0.1:<port>/<nonce>/...` when the
  /// proxy is running and [upstreamUrl] matches the configured server origin.
  String wrapUrl(String upstreamUrl) {
    final server = _server;
    if (!isRunning || server == null) return upstreamUrl;
    final uri = Uri.tryParse(upstreamUrl);
    if (uri == null ||
        uri.scheme.toLowerCase() != _upstreamOrigin.scheme ||
        uri.host.toLowerCase() != _upstreamOrigin.host.toLowerCase() ||
        uri.port != _upstreamOrigin.port) {
      return upstreamUrl;
    }
    final normalizedPath = uri.path.startsWith('/') ? uri.path : '/${uri.path}';
    final querySuffix = uri.hasQuery ? '?${uri.query}' : '';
    return 'http://127.0.0.1:${server.port}/$_nonce$normalizedPath$querySuffix';
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final server = _server;
    if (_closed || server == null) {
      await _safeSendStatus(request.response, HttpStatus.serviceUnavailable);
      return;
    }

    if (request.method != 'GET' && request.method != 'HEAD') {
      await _safeSendStatus(request.response, HttpStatus.methodNotAllowed);
      return;
    }

    final reqPath = request.uri.path;
    final noncePrefix = '/$_nonce/';
    if (!reqPath.startsWith(noncePrefix)) {
      await _safeSendStatus(request.response, HttpStatus.forbidden);
      return;
    }

    final upstreamPath = reqPath.substring('/$_nonce'.length);
    final upstreamUri = Uri(
      scheme: _upstreamOrigin.scheme,
      host: _upstreamOrigin.host,
      port: _upstreamOrigin.port,
      path: upstreamPath,
      query: request.uri.hasQuery ? request.uri.query : null,
    );

    try {
      final upstreamReq = await _client.openUrl(request.method, upstreamUri);
      upstreamReq.followRedirects = true;
      for (final header in _forwardedRequestHeaders) {
        final value = request.headers.value(header);
        if (value != null && value.isNotEmpty) {
          upstreamReq.headers.set(header, value);
        }
      }
      upstreamReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (_accessToken.isNotEmpty) {
        upstreamReq.headers.set('X-Emby-Token', _accessToken);
      }

      final upstreamRes = await upstreamReq.close();
      final res = request.response;
      res.statusCode = upstreamRes.statusCode;

      for (final header in _forwardedResponseHeaders) {
        final values = upstreamRes.headers[header];
        if (values != null && values.isNotEmpty) {
          res.headers.set(header, values.join(', '));
        }
      }

      final contentType = upstreamRes.headers.contentType?.mimeType ?? '';
      final isPlaylist =
          upstreamPath.toLowerCase().endsWith('.m3u8') ||
          contentType.toLowerCase().contains('mpegurl');

      if (isPlaylist && request.method == 'GET') {
        final bodyBytes = await _collectBytes(upstreamRes);
        final decoded = utf8.decode(bodyBytes, allowMalformed: true);
        final proxyPrefix = 'http://127.0.0.1:${server.port}/$_nonce';
        final rewritten = rewritePlaylistUrls(
          decoded,
          upstreamOriginPrefix: _upstreamPrefix,
          alternateOriginPrefix: _explicitPortOriginPrefix,
          proxyPrefix: proxyPrefix,
          nonce: _nonce,
        );
        final outBytes = utf8.encode(rewritten);
        res.contentLength = outBytes.length;
        res.add(outBytes);
        await res.close();
        return;
      }

      if (upstreamRes.contentLength >= 0) {
        res.contentLength = upstreamRes.contentLength;
      }
      if (request.method != 'HEAD') {
        await res.addStream(upstreamRes);
      } else {
        await upstreamRes.drain<void>();
      }
      await res.close();
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint(
          '[jellyfin_proxy] upstream error: ${sanitizePlaybackError('$error')}',
        );
      }
      await _safeSendStatus(request.response, HttpStatus.badGateway);
    }
  }

  static Future<Uint8List> _collectBytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Future<void> _safeSendStatus(
    HttpResponse response,
    int statusCode,
  ) async {
    try {
      response.statusCode = statusCode;
      await response.close();
    } on Object {
      // Ignore secondary socket errors when headers were already sent or the
      // downstream player aborted the request during seek/teardown.
    }
  }

  /// Rewrites absolute-origin and root-relative URLs inside an HLS `.m3u8`
  /// playlist so sub-playlists, media segments, maps, and keys stay routed
  /// through `/<nonce>/...` while leaving directory-relative lines untouched.
  static String rewritePlaylistUrls(
    String body, {
    required String upstreamOriginPrefix,
    String? alternateOriginPrefix,
    required String proxyPrefix,
    required String nonce,
  }) {
    final lineBreak = body.contains('\r\n') ? '\r\n' : '\n';
    final lines = body.split(RegExp(r'\r?\n'));
    final originPrefixes = <String>[
      upstreamOriginPrefix,
      if (alternateOriginPrefix != null &&
          alternateOriginPrefix != upstreamOriginPrefix)
        alternateOriginPrefix,
    ];
    final uriAttrPattern = RegExp(r'URI="([^"]*)"');
    final noncePrefix = '/$nonce/';

    final out = <String>[];
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        out.add(line);
        continue;
      }

      if (trimmed.startsWith('#')) {
        if (!line.contains('URI="')) {
          out.add(line);
          continue;
        }
        final rewrittenComment = line.replaceAllMapped(uriAttrPattern, (match) {
          final target = match.group(1)!;
          final replaced = _rewriteTarget(
            target,
            originPrefixes: originPrefixes,
            proxyPrefix: proxyPrefix,
            noncePrefix: noncePrefix,
          );
          return 'URI="$replaced"';
        });
        out.add(rewrittenComment);
        continue;
      }

      out.add(
        _rewriteTarget(
          trimmed,
          originPrefixes: originPrefixes,
          proxyPrefix: proxyPrefix,
          noncePrefix: noncePrefix,
        ),
      );
    }
    return out.join(lineBreak);
  }

  static String _rewriteTarget(
    String target, {
    required List<String> originPrefixes,
    required String proxyPrefix,
    required String noncePrefix,
  }) {
    for (final origin in originPrefixes) {
      if (target.startsWith('$origin/')) {
        return '$proxyPrefix${target.substring(origin.length)}';
      }
      if (target == origin) {
        return '$proxyPrefix/';
      }
    }
    if (target.startsWith('/') && !target.startsWith(noncePrefix)) {
      return '${noncePrefix.substring(0, noncePrefix.length - 1)}$target';
    }
    return target;
  }

  /// Shuts down the loopback server and releases HTTP connections.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
    if (_ownsClient) {
      _client.close(force: true);
    }
  }
}
