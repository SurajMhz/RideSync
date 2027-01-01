// A tiny web server on this phone. A friend on the same Wi-Fi downloads the app
// from it. It stops after 10 minutes. Used by share_app_screen.dart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// A short-lived, single-file server for an explicitly selected Wi-Fi link.
/// Nothing from the request is used to construct a filesystem path.
final class ApkServer {
  ApkServer._(
    this._server,
    this._apk,
    this._bytes,
    this._version,
    this.url,
    this._onExpired,
    Duration lifetime,
  ) : expiresAt = DateTime.now().add(lifetime) {
    _timer = Timer(lifetime, _expire);
    _server.idleTimeout = const Duration(seconds: 15);
    _server.listen(_serve, onError: (Object _) => _expire(), onDone: _expire);
  }

  final HttpServer _server;
  final File _apk;
  final int _bytes;
  final String _version;
  final void Function() _onExpired;
  late final Timer _timer;
  Future<void>? _closing;

  final Uri url;
  final DateTime expiresAt;

  static Future<ApkServer> start({
    required InternetAddress address,
    required File apk,
    required String version,
    required void Function() onExpired,
    Duration lifetime = const Duration(minutes: 10),
  }) async {
    if (!_private(address)) {
      throw ArgumentError('Select a private Wi-Fi address.');
    }
    if (lifetime <= Duration.zero) {
      throw ArgumentError('Choose a positive sharing duration.');
    }
    final bytes = await apk.length();
    if (bytes == 0) throw const FileSystemException('Empty installer');
    final random = Random.secure();
    // A random part in the link, so nobody on the Wi-Fi can guess the address.
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final server = await HttpServer.bind(address, 0);
    return ApkServer._(
      server,
      apk,
      bytes,
      version.replaceAll(RegExp(r'[^a-zA-Z0-9.+_-]'), '_'),
      Uri(
        scheme: 'http',
        host: address.address,
        port: server.port,
        path: '/$token',
      ),
      onExpired,
      lifetime,
    );
  }

  static bool _private(InternetAddress? address) {
    if (address == null || address.type != InternetAddressType.IPv4) {
      return false;
    }
    final ip = address.rawAddress;
    return ip[0] == 10 ||
        (ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31) ||
        (ip[0] == 192 && ip[1] == 168);
  }

  Future<void> close() {
    _timer.cancel();
    return _closing ??= _server.close(force: true).then<void>((_) {});
  }

  void _expire() {
    if (_closing != null) return;
    unawaited(close());
    _onExpired();
  }

  // Answers one request. Only two addresses work: the page and the app file.
  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    response.done.ignore();
    try {
      response.persistentConnection = false;
      response.headers
        ..set('Cache-Control', 'no-store')
        ..set('Referrer-Policy', 'no-referrer')
        ..set('X-Content-Type-Options', 'nosniff')
        ..set(
          'Content-Security-Policy',
          "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'",
        );

      final path = request.uri.toString();
      final filename = 'RideSync-$_version.apk';
      final download = '${url.path}/$filename';
      final head = request.method == 'HEAD';
      if (_closing != null ||
          !DateTime.now().isBefore(expiresAt) ||
          !_private(request.connectionInfo?.remoteAddress) ||
          request.headers.value('host') != url.authority ||
          (path != url.path && path != download)) {
        response.statusCode = HttpStatus.notFound;
      } else if (!head && request.method != 'GET') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set('Allow', 'GET, HEAD');
      } else if (path == url.path) {
        final page = utf8.encode(_landingPage(download));
        response.headers.contentType = ContentType.html;
        response.contentLength = page.length;
        if (!head) response.add(page);
      } else {
        response.headers
          ..set('Content-Type', 'application/vnd.android.package-archive')
          ..set('Content-Disposition', 'attachment; filename="$filename"');
        response.contentLength = _bytes;
        if (!head) await response.addStream(_apk.openRead());
      }
      await response.close();
    } on Object {
      // A friend may cancel the transfer, or the sender may stop sharing
      // mid-stream. Neither should take down the app or the other downloads.
      Future.sync(response.close).ignore();
    }
  }

  String _landingPage(String download) =>
      '''<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Get RideSync for Android</title>
<style>
body{margin:0;background:#101011;color:#fff;font:16px/1.5 system-ui,sans-serif}
main{max-width:26rem;margin:12vh auto;padding:1.6rem}
h1{font-size:2.6rem;letter-spacing:-.06em;margin:0}
span{color:#ff4e3b}
p{color:#c9c9cc}
a{display:block;text-align:center;border-radius:2rem;background:white;color:#111;
font-weight:650;text-decoration:none;padding:.95rem;margin:2rem 0}
small{color:#aaa}
</style></head>
<body><main>
<h1>RideSync<span>.</span></h1>
<p>Android · Version $_version · ${(_bytes / 1000000).toStringAsFixed(1)} MB</p>
<p>Keep both phones on this Wi-Fi or hotspot and leave the sender’s sharing screen open until the download finishes.</p>
<a href="$download" download>Download APK</a>
<small>Only install this copy if you trust the sender. Open the downloaded file on your Android phone to install it.</small>
</main></body></html>''';
}
