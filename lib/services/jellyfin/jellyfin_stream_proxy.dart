import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;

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
///
/// By default (when no custom [HttpClient] is injected and
/// [useBackgroundIsolate] is `true`), TLS decryption and HLS segment streaming
/// run inside a dedicated worker [Isolate] so network I/O never competes with
/// the Flutter UI frame loop.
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

  final String _baseUrl;
  final Uri _upstreamOrigin;
  final String _accessToken;
  final HttpClient? _injectedClient;
  late final HttpClient _client;
  final bool _ownsClient;
  final String _nonce;
  final bool useBackgroundIsolate;
  final bool _enableDebugLogs;

  HttpServer? _server;
  Isolate? _isolate;
  SendPort? _controlSendPort;
  ReceivePort? _isolateExitPort;
  StreamSubscription<dynamic>? _isolateExitSub;
  Future<void>? _startFuture;
  int? _boundPort;
  bool _closed = false;

  JellyfinStreamProxy({
    required String baseUrl,
    required this._accessToken,
    HttpClient? httpClient,
    this.useBackgroundIsolate = true,
    String? nonce,
    bool? enableDebugLogs,
  }) : _baseUrl = baseUrl,
       _upstreamOrigin = _parseOrigin(baseUrl),
       _injectedClient = httpClient,
       _ownsClient = httpClient == null,
       _nonce = nonce ?? _generateNonce(),
       _enableDebugLogs = enableDebugLogs ?? kDebugMode {
    if (httpClient != null || !useBackgroundIsolate) {
      _client = (httpClient ?? HttpClient())..autoUncompress = false;
    }
  }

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

  static String _sanitizeLogText(String raw) {
    final strippedUrls = raw.replaceAllMapped(
      RegExp(r'(https?://[^\s?]+)\?[^\s]*'),
      (m) => m.group(1)!,
    );
    return strippedUrls
        .replaceAllMapped(
          RegExp(
            r'(api_?key|access_?token|token|x-emby-token)\s*"?\s*[:=]\s*"?[^\s&",;]+"?',
            caseSensitive: false,
          ),
          (m) => '${m.group(1)}=[REDACTED]',
        )
        .trim();
  }

  bool get isRunning => !_closed && (_server != null || _boundPort != null);

  int? get port => _server?.port ?? _boundPort;

  @visibleForTesting
  bool get runsInBackgroundIsolate => _isolate != null;

  static String _formatOriginHost(String host) =>
      host.contains(':') ? '[$host]' : host;

  bool _matchesUpstreamOrigin(Uri uri) =>
      uri.scheme.toLowerCase() == _upstreamOrigin.scheme &&
      uri.host.toLowerCase() == _upstreamOrigin.host.toLowerCase() &&
      uri.port == _upstreamOrigin.port;

  String get _upstreamPrefix {
    final host = _formatOriginHost(_upstreamOrigin.host);
    final isDefaultPort =
        (_upstreamOrigin.scheme == 'https' && _upstreamOrigin.port == 443) ||
        (_upstreamOrigin.scheme == 'http' && _upstreamOrigin.port == 80);
    return isDefaultPort
        ? '${_upstreamOrigin.scheme}://$host'
        : '${_upstreamOrigin.scheme}://$host:${_upstreamOrigin.port}';
  }

  String? get _explicitPortOriginPrefix {
    final host = _formatOriginHost(_upstreamOrigin.host);
    final isDefaultPort =
        (_upstreamOrigin.scheme == 'https' && _upstreamOrigin.port == 443) ||
        (_upstreamOrigin.scheme == 'http' && _upstreamOrigin.port == 80);
    return isDefaultPort
        ? '${_upstreamOrigin.scheme}://$host:${_upstreamOrigin.port}'
        : null;
  }

  /// Starts listening on `127.0.0.1:0`. Concurrent calls share the same startup
  /// future and calling again when already running is a no-op.
  Future<void> start() {
    if (_closed || isRunning) return Future<void>.value();
    final existing = _startFuture;
    if (existing != null) return existing;
    late final Future<void> future;
    future = _startInternal().whenComplete(() {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
    });
    _startFuture = future;
    return future;
  }

  Future<void> _startInternal() async {
    if (_closed || isRunning) return;

    if (_injectedClient == null && useBackgroundIsolate) {
      final readyPort = ReceivePort();
      final errorPort = ReceivePort();
      final exitPort = ReceivePort();
      final completer = Completer<Object?>();
      late final StreamSubscription<dynamic> readySub;
      late final StreamSubscription<dynamic> errorSub;
      late final StreamSubscription<dynamic> exitSub;
      Isolate? isolate;

      readySub = readyPort.listen((msg) {
        if (!completer.isCompleted) completer.complete(msg);
      });
      errorSub = errorPort.listen((err) {
        if (!completer.isCompleted) {
          completer.complete(('error', _sanitizeLogText('$err')));
        }
      });
      exitSub = exitPort.listen((_) {
        if (!completer.isCompleted) {
          completer.complete(('error', 'Proxy isolate exited unexpectedly'));
        } else if (isolate != null && identical(_isolate, isolate)) {
          _isolate = null;
          _controlSendPort = null;
          _boundPort = null;
          _isolateExitSub = null;
          _isolateExitPort = null;
          unawaited(exitSub.cancel());
          exitPort.close();
        }
      });

      try {
        isolate = await Isolate.spawn(
          _proxyIsolateMain,
          _ProxyIsolateInit(
            baseUrl: _baseUrl,
            accessToken: _accessToken,
            nonce: _nonce,
            enableDebugLogs: _enableDebugLogs,
            replyPort: readyPort.sendPort,
          ),
          onError: errorPort.sendPort,
          onExit: exitPort.sendPort,
          debugName: 'jellyfin_stream_proxy',
        );
        final first = await completer.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => ('error', 'Proxy isolate startup timed out'),
        );
        if (first case (final int boundPort, final SendPort controlPort)) {
          if (_closed) {
            final ackPort = ReceivePort();
            controlPort.send(('close', ackPort.sendPort));
            await ackPort.first.timeout(
              const Duration(seconds: 1),
              onTimeout: () => 'timeout',
            );
            ackPort.close();
            await exitSub.cancel();
            exitPort.close();
            isolate.kill(priority: Isolate.immediate);
            return;
          }
          _isolate = isolate;
          _boundPort = boundPort;
          _controlSendPort = controlPort;
          _isolateExitPort = exitPort;
          _isolateExitSub = exitSub;
          return;
        }
        if (first case ('error', final String errorMsg)) {
          throw HttpException(
            'Failed to start proxy isolate: ${_sanitizeLogText(errorMsg)}',
          );
        }
        throw const HttpException('Failed to start proxy isolate');
      } on Object {
        await exitSub.cancel();
        exitPort.close();
        isolate?.kill(priority: Isolate.immediate);
        rethrow;
      } finally {
        await readySub.cancel();
        await errorSub.cancel();
        readyPort.close();
        errorPort.close();
      }
    }

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen(
      (req) => unawaited(_handleRequest(req)),
      onError: (Object error, StackTrace _) {
        if (_enableDebugLogs) {
          stderr.writeln(
            '[jellyfin_proxy] server error: ${_sanitizeLogText('$error')}',
          );
        }
      },
    );
  }

  /// Wraps [upstreamUrl] into `http://127.0.0.1:<port>/<nonce>/...` when the
  /// proxy is running and [upstreamUrl] matches the configured server origin.
  String wrapUrl(String upstreamUrl) {
    final activePort = port;
    if (!isRunning || activePort == null) return upstreamUrl;
    final uri = Uri.tryParse(upstreamUrl);
    if (uri == null || !_matchesUpstreamOrigin(uri)) {
      return upstreamUrl;
    }
    final normalizedPath = uri.path.startsWith('/') ? uri.path : '/${uri.path}';
    return uri
        .replace(
          scheme: 'http',
          host: '127.0.0.1',
          port: activePort,
          path: '/$_nonce$normalizedPath',
        )
        .toString();
  }

  Future<void> _handleRequest(HttpRequest request) async {
    final server = _server;
    if (_closed || server == null) {
      await _safeSendStatus(request.response, HttpStatus.serviceUnavailable);
      return;
    }
    final serverPort = server.port;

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
      var currentUri = upstreamUri;
      late HttpClientResponse upstreamRes;
      const maxRedirects = 5;
      for (var hop = 0; ; hop++) {
        final upstreamReq = await _client.openUrl(request.method, currentUri);
        upstreamReq.followRedirects = false;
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

        final candidate = await upstreamReq.close();
        final status = candidate.statusCode;
        final location = candidate.headers.value(HttpHeaders.locationHeader);
        final isRedirect =
            status == HttpStatus.movedPermanently ||
            status == HttpStatus.found ||
            status == HttpStatus.movedTemporarily ||
            status == HttpStatus.seeOther ||
            status == HttpStatus.temporaryRedirect ||
            status == HttpStatus.permanentRedirect;
        if (!isRedirect || location == null || location.isEmpty) {
          upstreamRes = candidate;
          break;
        }

        await candidate.drain<void>();
        if (hop >= maxRedirects) {
          await _safeSendStatus(request.response, HttpStatus.badGateway);
          return;
        }
        final resolved = currentUri.resolve(location);
        if (!_matchesUpstreamOrigin(resolved)) {
          await _safeSendStatus(request.response, HttpStatus.badGateway);
          return;
        }
        currentUri = resolved;
      }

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
          currentUri.path.toLowerCase().endsWith('.m3u8') ||
          contentType.toLowerCase().contains('mpegurl');

      if (isPlaylist && request.method == 'GET') {
        final bodyBytes = await _collectBytes(upstreamRes);
        final decoded = utf8.decode(bodyBytes, allowMalformed: true);
        final proxyPrefix = 'http://127.0.0.1:$serverPort/$_nonce';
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
      if (_enableDebugLogs) {
        stderr.writeln(
          '[jellyfin_proxy] upstream error: ${_sanitizeLogText('$error')}',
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
    } on Object {
      // Headers already sent; still close the response below.
    }
    try {
      await response.close();
    } on Object {
      // Ignore secondary socket errors during abort/teardown.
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

  /// Shuts down the loopback server (and worker isolate if running) and
  /// releases HTTP connections.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    final control = _controlSendPort;
    final isolate = _isolate;
    final exitSub = _isolateExitSub;
    final exitPort = _isolateExitPort;
    _controlSendPort = null;
    _isolate = null;
    _boundPort = null;
    _isolateExitSub = null;
    _isolateExitPort = null;

    if (control != null) {
      final ackPort = ReceivePort();
      control.send(('close', ackPort.sendPort));
      await ackPort.first.timeout(
        const Duration(seconds: 1),
        onTimeout: () => 'timeout',
      );
      ackPort.close();
    }
    await exitSub?.cancel();
    exitPort?.close();
    isolate?.kill(priority: Isolate.immediate);

    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
    if (_ownsClient && (_injectedClient != null || !useBackgroundIsolate)) {
      _client.close(force: true);
    }
  }
}

class _ProxyIsolateInit {
  final String baseUrl;
  final String accessToken;
  final String nonce;
  final bool enableDebugLogs;
  final SendPort replyPort;

  const _ProxyIsolateInit({
    required this.baseUrl,
    required this.accessToken,
    required this.nonce,
    required this.enableDebugLogs,
    required this.replyPort,
  });
}

Future<void> _proxyIsolateMain(_ProxyIsolateInit init) async {
  final inner = JellyfinStreamProxy(
    baseUrl: init.baseUrl,
    accessToken: init.accessToken,
    useBackgroundIsolate: false,
    nonce: init.nonce,
    enableDebugLogs: init.enableDebugLogs,
  );
  final controlPort = ReceivePort();
  try {
    await inner.start();
    init.replyPort.send((inner.port!, controlPort.sendPort));
  } on Object catch (error) {
    controlPort.close();
    init.replyPort.send((
      'error',
      JellyfinStreamProxy._sanitizeLogText('$error'),
    ));
    return;
  }

  await for (final message in controlPort) {
    if (message case ('close', final SendPort ack)) {
      await inner.close();
      ack.send('closed');
      controlPort.close();
      break;
    }
  }
}
