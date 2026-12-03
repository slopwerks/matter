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
}
