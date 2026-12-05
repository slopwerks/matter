import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:media_kit/media_kit.dart';

import 'media_preparation.dart';
import 'prepared_media_source.dart';

bool _privateAddress(InternetAddress address) {
  if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
    return true;
  }
  final bytes = address.rawAddress;
  if (bytes.length == 16) {
    if (bytes[0] & 0xfe == 0xfc || bytes.every((b) => b == 0)) return true;
    if (bytes.take(10).every((b) => b == 0) &&
        bytes[10] == 255 &&
        bytes[11] == 255) {
      return _privateAddress(InternetAddress.fromRawAddress(bytes.sublist(12)));
    }
    return false;
  }
  return bytes[0] == 0 ||
      bytes[0] == 10 ||
      bytes[0] == 127 ||
      bytes[0] >= 224 ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 192 && bytes[1] == 168) ||
      (bytes[0] == 169 && bytes[1] == 254) ||
      (bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
}

void _validateLocation(Uri uri) {
  if (!['http', 'https'].contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const HttpException('Invalid video location');
  }
}

/// A private, playback-lifetime HTTP relay. It forwards byte ranges without
/// buffering a whole video, and never gives the native player a bearer token.
Future<PreparedMediaSource> prepareStreamingMediaSource(
  Uri url,
  String filename, {
  Map<String, String> httpHeaders = const {},
  required MediaPreparation preparation,
}) async {
  preparation.throwIfCancelled();
  _validateLocation(url);
  Future<List<InternetAddress>>? initialLookup;
  Future<List<InternetAddress>> originalAddresses() =>
      initialLookup ??= InternetAddress.lookup(url.host);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final random = Random.secure();
  final path =
      '/${List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  // Preserve byte lengths even if an upstream ignores Accept-Encoding.
  final transport = HttpClient()..autoUncompress = false;
  transport.findProxy = (_) => 'DIRECT';
  transport.connectionFactory = (uri, proxyHost, proxyPort) async {
    final original = await originalAddresses();
    final addresses = uri.host == url.host
        ? original
        : await InternetAddress.lookup(uri.host);
    if (addresses.isEmpty ||
        (!original.every(_privateAddress) && addresses.any(_privateAddress))) {
      throw const HttpException('Private video location');
    }
    var cancelled = false;
    ConnectionTask<Socket>? pendingConnection;
    Socket? connected;
    Future<Socket> connect() async {
      for (var index = 0; index < addresses.length; index++) {
        try {
          if (cancelled) {
            throw const SocketException('Video connection cancelled');
          }
          pendingConnection = await Socket.startConnect(
            addresses[index],
            uri.port,
          );
          if (cancelled) pendingConnection!.cancel();
          connected = await pendingConnection!.socket;
          if (uri.scheme == 'https') {
            // A custom HttpClient connectionFactory must establish TLS itself.
            // Verify against the original hostname, not its pinned IP address.
            connected = await SecureSocket.secure(connected!, host: uri.host);
          }
          if (cancelled) {
            connected!.destroy();
            throw const SocketException('Video connection cancelled');
          }
          return connected!;
        } catch (_) {
          connected?.destroy();
          if (cancelled || index == addresses.length - 1) rethrow;
        }
      }
      throw const SocketException('No video address');
    }

    return ConnectionTask.fromSocket(connect(), () {
      cancelled = true;
      pendingConnection?.cancel();
      connected?.destroy();
    });
  };
  final client = IOClient(transport);
  final pending = <Completer<void>>{};
  final sockets = <Socket>{};
  Future<void>? closing;
  Future<void> close() => closing ??= () async {
    for (final abort in pending.toList()) {
      if (!abort.isCompleted) abort.complete();
    }
    client.close();
    for (final socket in sockets.toList()) {
      socket.destroy();
    }
    await server.close(force: true);
  }();

  final detach = preparation.onCancel(() => unawaited(close()));
  server.listen((request) async {
    if (request.uri.path != path ||
        !['GET', 'HEAD'].contains(request.method) ||
        request.headers.value(HttpHeaders.hostHeader) !=
            '127.0.0.1:${server.port}') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final abort = Completer<void>();
    pending.add(abort);
    void cancel() {
      if (!abort.isCompleted) abort.complete();
    }

    Socket? downstream;
    StreamSubscription<dynamic>? disconnect;
    var sentHeaders = false;
    try {
      // Detach without writing any response bytes. This allows EOF detection
      // before DNS/connect/TLS and upstream headers, without sending a false 200.
      downstream = await request.response.detachSocket(writeHeaders: false);
      sockets.add(downstream);
      disconnect = downstream.listen(
        (_) {},
        onDone: cancel,
        onError: (Object _) => cancel(),
      );
      var target = url;
      final headers = Map<String, String>.of(httpHeaders)
        ..removeWhere((name, _) => name.toLowerCase() == 'accept-encoding')
        ..['accept-encoding'] = 'identity';
      for (final name in ['range', 'if-range']) {
        final value = request.headers.value(name);
        if (value != null) headers[name] = value;
      }
      for (var redirects = 0; ; redirects++) {
        final outgoing =
            http.AbortableRequest(
                request.method,
                target,
                abortTrigger: abort.future,
              )
              ..followRedirects = false
              ..headers.addAll(headers);
        final response = await client.send(outgoing);
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          await response.stream.listen((_) {}).cancel();
          if (redirects >= 5) {
            throw const HttpException('Too many video redirects');
          }
          final location = response.headers['location'];
          if (location == null) {
            throw const HttpException('Missing video location');
          }
          final next = target.resolve(location);
          _validateLocation(next);
          if (target.scheme == 'https' && next.scheme != 'https') {
            throw const HttpException('Insecure video redirect');
          }
          if (next.origin != target.origin) {
            headers.removeWhere(
              (name, _) =>
                  ['authorization', 'cookie'].contains(name.toLowerCase()),
            );
          }
          if (abort.isCompleted) {
            throw const HttpException('Video request closed');
          }
          target = next;
          continue;
        }
        final responseHeaders = StringBuffer(
          'HTTP/1.1 ${response.statusCode} Video\r\nConnection: close\r\n',
        );
        for (final name in [
          'content-type',
          'content-length',
          'content-encoding',
          'content-range',
          'accept-ranges',
          'etag',
          'last-modified',
        ]) {
          final value = response.headers[name];
          if (value != null && !value.contains('\r') && !value.contains('\n')) {
            responseHeaders.write('$name: $value\r\n');
          }
        }
        responseHeaders.write('\r\n');
        downstream.add(latin1.encode(responseHeaders.toString()));
        sentHeaders = true;
        if (request.method == 'HEAD') {
          await response.stream.listen((_) {}).cancel();
        } else {
          await for (final chunk in response.stream) {
            downstream.add(chunk);
            await downstream.flush();
          }
        }
        break;
      }
    } catch (_) {
      if (closing == null && !sentHeaders && !abort.isCompleted) {
        try {
          downstream?.add(
            latin1.encode(
              [
                'HTTP/1.1 502 Bad Gateway',
                'Connection: close',
                'Content-Length: 0',
                '',
                '',
              ].join(String.fromCharCodes([13, 10])),
            ),
          );
        } catch (_) {}
      }
    } finally {
      cancel();
      pending.remove(abort);
      try {
        if (downstream != null) {
          await downstream.close();
        } else {
          await request.response.close();
        }
      } catch (_) {
      } finally {
        await disconnect?.cancel();
        sockets.remove(downstream);
        downstream?.destroy();
      }
    }
  });
  if (preparation.isCancelled) {
    await close();
    preparation.throwIfCancelled();
  }
  return PreparedMediaSource(
    media: Media('http://127.0.0.1:${server.port}$path'),
    cleanup: () async {
      detach();
      await close();
    },
  );
}
