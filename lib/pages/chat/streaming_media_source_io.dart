import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';

import 'media_preparation.dart';
import 'prepared_media_source.dart';

/// A private, playback-lifetime HTTP relay. It forwards byte ranges without
/// buffering a whole video, and never gives the native player a bearer token.
Future<PreparedMediaSource> prepareStreamingMediaSource(
  Uri url,
  String filename, {
  Map<String, String> httpHeaders = const {},
  required MediaPreparation preparation,
}) async {
  preparation.throwIfCancelled();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final random = Random.secure();
  final path =
      '/${List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  final clients = <http.Client>{};
  var closed = false;
  Future<void> close() async {
    if (closed) return;
    closed = true;
    for (final client in clients.toList()) {
      client.close();
    }
    await server.close(force: true);
  }

  final detach = preparation.onCancel(() => unawaited(close()));
  server.listen((request) async {
    if (request.uri.path != path || !['GET', 'HEAD'].contains(request.method)) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final client = http.Client();
    clients.add(client);
    try {
      var target = url;
      var headers = Map<String, String>.of(httpHeaders);
      for (final name in ['range', 'if-range']) {
        final value = request.headers.value(name);
        if (value != null) headers[name] = value;
      }
      for (var redirects = 0; ; redirects++) {
        if (!['http', 'https'].contains(target.scheme) ||
            target.userInfo.isNotEmpty) {
          throw const HttpException('Invalid video location');
        }
        final outgoing = http.Request(request.method, target)
          ..followRedirects = false
          ..headers.addAll(headers);
        final response = await client.send(outgoing);
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          if (redirects >= 5) {
            throw const HttpException('Too many video redirects');
          }
          final location = response.headers['location'];
          if (location == null) {
            throw const HttpException('Missing video location');
          }
          final next = target.resolve(location);
          if (target.scheme == 'https' && next.scheme != 'https') {
            throw const HttpException('Insecure video redirect');
          }
          if (next.origin != target.origin) {
            headers.removeWhere(
              (name, _) =>
                  ['authorization', 'cookie'].contains(name.toLowerCase()),
            );
          }
          // Close the redirect body without waiting for an unbounded stream.
          await response.stream.listen((_) {}).cancel();
          target = next;
          continue;
        }
        request.response.statusCode = response.statusCode;
        for (final name in [
          'content-type',
          'content-length',
          'content-range',
          'accept-ranges',
          'etag',
          'last-modified',
        ]) {
          final value = response.headers[name];
          if (value != null) request.response.headers.set(name, value);
        }
        request.response.bufferOutput = false;
        if (request.method == 'HEAD') {
          await response.stream.listen((_) {}).cancel();
        } else {
          await for (final chunk in response.stream) {
            request.response.add(chunk);
            await request.response.flush();
          }
        }
        break;
      }
    } catch (_) {
      if (!closed) {
        try {
          request.response.statusCode = HttpStatus.badGateway;
        } catch (_) {}
      }
    } finally {
      client.close();
      clients.remove(client);
      try {
        await request.response.close();
      } catch (_) {}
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
