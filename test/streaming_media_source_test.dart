import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matter/pages/chat/media_preparation.dart';
import 'package:matter/pages/chat/streaming_media_source.dart';

class _RealHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('first bytes arrive before upstream finishes; relay forwards ranges and closes', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final finish = Completer<void>();
      String? auth;
      String? range;
      origin.listen((request) async {
        auth = request.headers.value('authorization');
        range = request.headers.value('range');
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set('content-range', 'bytes 0-5/6');
        request.response.headers.set('accept-ranges', 'bytes');
        request.response.bufferOutput = false;
        request.response.add([1, 2, 3]);
        await request.response.flush();
        await finish.future;
        request.response.add([4, 5, 6]);
        await request.response.close();
      });
      final preparation = MediaPreparation();
      final source = await prepareStreamingMediaSource(
        Uri.parse('http://127.0.0.1:${origin.port}/video'),
        'clip.mp4',
        httpHeaders: {'Authorization': 'Bearer test-token'},
        preparation: preparation,
      );
      addTearDown(source.cleanup);
      final client = http.Client();
      addTearDown(client.close);
      final response = await client.send(
        http.Request('GET', Uri.parse(source.media.uri))
          ..headers['Range'] = 'bytes=0-5',
      );
      expect(response.statusCode, 206);
      expect(response.headers['content-range'], 'bytes 0-5/6');
      final first = Completer<void>();
      final bytes = <int>[];
      final completed = Completer<void>();
      response.stream.listen((data) {
        bytes.addAll(data);
        if (!first.isCompleted) first.complete();
      }, onDone: completed.complete);
      await first.future;
      expect(finish.isCompleted, isFalse);
      expect(bytes, [1, 2, 3]);
      expect(auth, 'Bearer test-token');
      expect(range, 'bytes=0-5');
      finish.complete();
      await completed.future;
      expect(bytes, [1, 2, 3, 4, 5, 6]);
      await source.cleanup();
      await source.cleanup();
      await expectLater(
        client.get(Uri.parse(source.media.uri)),
        throwsA(isA<http.ClientException>()),
      );
    }, _RealHttp());
  });

  test(
    'cross-origin redirect strips bearer token, secret path rejects outsiders',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          await origin.close(force: true);
          await cdn.close(force: true);
        });
        String? cdnAuth;
        String? cdnRange;
        var requests = 0;
        cdn.listen((request) async {
          cdnAuth = request.headers.value('authorization');
          cdnRange = request.headers.value('range');
          request.response.add([7, 8]);
          await request.response.close();
        });
        origin.listen((request) async {
          requests++;
          expect(request.headers.value('authorization'), 'Bearer test-token');
          request.response.statusCode = 307;
          request.response.headers.set(
            'location',
            'http://127.0.0.1:${cdn.port}/video',
          );
          await request.response.close();
        });
        final preparation = MediaPreparation();
        final source = await prepareStreamingMediaSource(
          Uri.parse('http://127.0.0.1:${origin.port}/video'),
          'clip.mp4',
          httpHeaders: {'Authorization': 'Bearer test-token'},
          preparation: preparation,
        );
        addTearDown(source.cleanup);
        final wrong = await http.get(
          Uri.parse(source.media.uri).replace(path: '/wrong'),
        );
        expect(wrong.statusCode, 404);
        expect(requests, 0);
        final response = await http.get(
          Uri.parse(source.media.uri),
          headers: {'Range': 'bytes=0-1'},
        );
        expect(response.bodyBytes, [7, 8]);
        expect(cdnAuth, isNull);
        expect(cdnRange, 'bytes=0-1');
        preparation.cancel();
        await source.cleanup();
      }, _RealHttp());
    },
  );

  test('HEAD, status codes, compressed lengths, invalid redirects and connection reuse', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      final peers = <int>{};
      var requests = 0;
      origin.listen((request) async {
        requests++;
        peers.add(request.connectionInfo!.remotePort);
        expect(request.headers.value('accept-encoding'), 'identity');
        switch (request.uri.path) {
          case '/gzip':
            final bytes = gzip.encode(List.filled(1000, 65));
            request.response.headers.set('content-encoding', 'gzip');
            request.response.contentLength = bytes.length;
            request.response.add(bytes);
          case '/head':
            expect(request.method, 'HEAD');
            request.response.headers.set('content-range', 'bytes 0-5/6');
            request.response.contentLength = 6;
          case '/bad':
            request.response.statusCode = 302;
            request.response.headers.set('location', 'file:///etc/passwd');
          case '/loop':
            request.response.statusCode = 302;
            request.response.headers.set('location', '/loop');
          default:
            request.response.statusCode = int.parse(
              request.uri.path.substring(1),
            );
        }
        await request.response.close();
      });
      Future<void> check(String path, int expected, {bool head = false}) async {
        final source = await prepareStreamingMediaSource(
          Uri.parse('http://127.0.0.1:${origin.port}$path'),
          'clip',
          preparation: MediaPreparation(),
        );
        try {
          final client = http.Client();
          try {
            final request = http.Request(
              head ? 'HEAD' : 'GET',
              Uri.parse(source.media.uri),
            );
            final response = await client.send(request);
            expect(response.statusCode, expected);
            final bytes = await response.stream.toBytes();
            if (head) {
              expect(bytes, isEmpty);
              expect(response.headers['content-length'], '6');
            }
            if (path == '/gzip') {
              expect(bytes, List.filled(1000, 65));
            }
          } finally {
            client.close();
          }
        } finally {
          await Future.wait([source.cleanup(), source.cleanup()]);
        }
      }

      await check('/gzip', 200);
      await check('/head', 200, head: true);
      for (final code in [404, 500, 502]) {
        await check('/$code', code);
      }
      await check('/bad', 502);
      await check('/loop', 502);
      final source = await prepareStreamingMediaSource(
        Uri.parse('http://127.0.0.1:${origin.port}/404'),
        'clip',
        preparation: MediaPreparation(),
      );
      final before = peers.length;
      await http.get(Uri.parse(source.media.uri));
      await http.get(Uri.parse(source.media.uri));
      expect(
        peers.length - before,
        1,
        reason: 'relay reuses its upstream connection',
      );
      final count = requests;
      expect(
        (await http.get(
          Uri.parse(source.media.uri),
          headers: {'host': 'evil.invalid'},
        )).statusCode,
        404,
      );
      expect(requests, count);
      await source.cleanup();
    }, _RealHttp());
  });

  test(
    'player disconnect aborts idle upstream and concurrent cleanup completes',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => origin.close(force: true));
        final started = Completer<void>();
        final stopped = Completer<void>();
        origin.listen((request) async {
          if (request.uri.path == '/seek') {
            request.response.persistentConnection = false;
            request.response.headers.chunkedTransferEncoding = false;
            final socket = await request.response.detachSocket(
              writeHeaders: true,
            );
            addTearDown(socket.destroy);
            socket.add(List.filled(65536, 1));
            await socket.flush();
            started.complete();
            socket.listen(
              (_) {},
              onDone: () {
                if (!stopped.isCompleted) stopped.complete();
              },
              onError: (Object _) {
                if (!stopped.isCompleted) stopped.complete();
              },
            );
          } else {
            await request.response.close();
          }
        });
        final source = await prepareStreamingMediaSource(
          Uri.parse('http://127.0.0.1:${origin.port}/seek'),
          'clip',
          preparation: MediaPreparation(),
        );
        addTearDown(source.cleanup);
        final player = HttpClient();
        final response = await (await player.getUrl(
          Uri.parse(source.media.uri),
        )).close();
        await response.first;
        await started.future;
        player.close(force: true);
        await stopped.future.timeout(const Duration(seconds: 3));
        await Future.wait([source.cleanup(), source.cleanup()]);
      }, _RealHttp());
    },
  );

  test('HTTPS encrypts and verifies hostname; refuses downgrade and survives IPv6 fallback', () async {
    // Process-local trust for localhost only; hostname verification stays on.
    SecurityContext.defaultContext.setTrustedCertificates(
      'test/fixtures/video_tls/cert.pem',
    );
    final serverContext = SecurityContext()
      ..useCertificateChain('test/fixtures/video_tls/cert.pem')
      ..usePrivateKey('test/fixtures/video_tls/key.pem');
    await HttpOverrides.runWithHttpOverrides(() async {
      final origin = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        serverContext,
      );
      addTearDown(() => origin.close(force: true));
      var calls = 0;
      origin.listen((request) async {
        calls++;
        if (request.uri.path == '/downgrade') {
          request.response.statusCode = 302;
          request.response.headers.set(
            'location',
            'http://127.0.0.1:1234/video',
          );
        } else {
          request.response.write('tls-video');
        }
        await request.response.close();
      });
      Future<http.Response> fetch(String host, String path) async {
        final source = await prepareStreamingMediaSource(
          Uri.parse('https://$host:${origin.port}$path'),
          'clip',
          preparation: MediaPreparation(),
        );
        try {
          return await http.get(Uri.parse(source.media.uri));
        } finally {
          await source.cleanup();
        }
      }

      final valid = await fetch('localhost', '/video');
      expect(valid.statusCode, 200);
      expect(valid.body, 'tls-video');
      final before = calls;
      expect(
        (await fetch('127.0.0.1', '/video')).statusCode,
        502,
        reason: 'certificate has localhost SAN only',
      );
      expect(
        calls,
        before,
        reason: 'bad certificate must not transmit HTTP credentials',
      );
      expect((await fetch('localhost', '/downgrade')).statusCode, 502);
    }, _RealHttp());
  });

  test(
    'player disconnect before upstream headers cancels that request',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => origin.close(force: true));
        final started = Completer<void>();
        final stopped = Completer<void>();
        origin.listen((request) async {
          final socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          addTearDown(socket.destroy);
          socket.listen(
            (_) {},
            onDone: () {
              if (!stopped.isCompleted) stopped.complete();
            },
            onError: (Object _) {
              if (!stopped.isCompleted) stopped.complete();
            },
          );
          started.complete();
        });
        final source = await prepareStreamingMediaSource(
          Uri.parse('http://127.0.0.1:${origin.port}/slow'),
          'clip',
          preparation: MediaPreparation(),
        );
        addTearDown(source.cleanup);
        final uri = Uri.parse(source.media.uri);
        final player = await Socket.connect(uri.host, uri.port);
        player.write(
          [
            'GET ${uri.path} HTTP/1.1',
            'Host: ${uri.host}:${uri.port}',
            '',
            '',
          ].join(String.fromCharCodes([13, 10])),
        );
        await player.flush();
        await started.future.timeout(const Duration(seconds: 3));
        player.destroy();
        await stopped.future.timeout(const Duration(seconds: 3));
      }, _RealHttp());
    },
  );
}
