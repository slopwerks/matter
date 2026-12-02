import 'package:flutter_test/flutter_test.dart';
import 'package:matter/features/matrix_html/matrix_link_preview.dart';
import 'package:matter/features/matrix_html/matrix_link_router.dart';
import 'package:matter/pages/chat/message_text.dart';

void main() {
  group('parseMatrixLink', () {
    test('parses matrix.to user, room, alias, and event URIs', () {
      expect(
        parseMatrixLink(Uri.parse('https://matrix.to/#/@alice:example.org')),
        isA<MatrixUserLinkTarget>().having(
          (t) => t.userId,
          'userId',
          '@alice:example.org',
        ),
      );
      expect(
        parseMatrixLink(
          Uri.parse(
            'https://matrix.to/#/!room1:example.org?via=one.org&via=two.org',
          ),
        ),
        isA<MatrixRoomLinkTarget>()
            .having((t) => t.roomIdOrAlias, 'roomId', '!room1:example.org')
            .having((t) => t.via, 'via', ['one.org', 'two.org']),
      );
      expect(
        parseMatrixLink(
          Uri.parse('https://matrix.to/#/%23dev%3Aexample.org?via=example.org'),
        ),
        isA<MatrixRoomLinkTarget>()
            .having((t) => t.roomIdOrAlias, 'alias', '#dev:example.org')
            .having((t) => t.via, 'via', ['example.org']),
      );
      expect(
        parseMatrixLink(
          Uri.parse(
            'https://matrix.to/#/!room1:example.org/%24evt%2F1?via=example.org',
          ),
        ),
        isA<MatrixEventLinkTarget>()
            .having((t) => t.roomIdOrAlias, 'roomId', '!room1:example.org')
            .having((t) => t.eventId, 'eventId', r'$evt/1')
            .having((t) => t.via, 'via', ['example.org']),
      );
    });

    test('parses matrix: scheme user, room, roomid, and event URIs', () {
      expect(
        parseMatrixLink(Uri.parse('matrix:u/alice:example.org')),
        isA<MatrixUserLinkTarget>().having(
          (t) => t.userId,
          'userId',
          '@alice:example.org',
        ),
      );
      expect(
        parseMatrixLink(Uri.parse('matrix:r/dev:example.org?via=a.org')),
        isA<MatrixRoomLinkTarget>()
            .having((t) => t.roomIdOrAlias, 'alias', '#dev:example.org')
            .having((t) => t.via, 'via', ['a.org']),
      );
      expect(
        parseMatrixLink(Uri.parse('matrix:roomid/room1:example.org')),
        isA<MatrixRoomLinkTarget>().having(
          (t) => t.roomIdOrAlias,
          'roomId',
          '!room1:example.org',
        ),
      );
      expect(
        parseMatrixLink(
          Uri.parse('matrix:roomid/room1:example.org/e/event42?via=b.org'),
        ),
        isA<MatrixEventLinkTarget>()
            .having((t) => t.roomIdOrAlias, 'roomId', '!room1:example.org')
            .having((t) => t.eventId, 'eventId', r'$event42')
            .having((t) => t.via, 'via', ['b.org']),
      );
    });

    test('rejects non-matrix or malformed URIs', () {
      expect(
        parseMatrixLink(Uri.parse('https://example.org/#/!room:example.org')),
        isNull,
      );
      expect(parseMatrixLink(Uri.parse('matrix:unknown/foo:bar')), isNull);
      expect(
        parseMatrixLink(
          Uri.parse('https://matrix.to/#/!room:example.org:99999'),
        ),
        isNull,
      );
    });
  });

  group('detectMessageUrls & extractStandaloneMatrixLink', () {
    test('detects matrix: and bare matrix.to links in plain text', () {
      final matrixScheme = detectMessageUrls('来这里 matrix:r/dev:example.org 看看');
      expect(matrixScheme, hasLength(1));
      expect(matrixScheme.single.uri.scheme, 'matrix');

      final bareMatrixTo = detectMessageUrls(
        '群聊 matrix.to/#/!room:example.org',
      );
      expect(bareMatrixTo, hasLength(1));
      expect(
        parseMatrixLink(bareMatrixTo.single.uri),
        isA<MatrixRoomLinkTarget>(),
      );
    });

    test(
      'extracts standalone Matrix link only when message has no extra text',
      () {
        expect(
          extractStandaloneMatrixLink(
            content: 'https://matrix.to/#/!room:example.org',
          )?.target,
          isA<MatrixRoomLinkTarget>(),
        );
        expect(
          extractStandaloneMatrixLink(
            content: '进群 https://matrix.to/#/!room:example.org 看看',
          ),
          isNull,
        );
        expect(
          extractStandaloneMatrixLink(
            content: '#Dev',
            formattedBody: '<p><a href="https://matrix.to/#/%23dev%3Aexample.org">#Dev</a></p>',
          )?.target,
          isA<MatrixRoomLinkTarget>(),
        );
        // @Alice mention stays an inline pill rather than a standalone card.
        expect(
          extractStandaloneMatrixLink(
            content: '@Alice',
            formattedBody: '<p><a href="https://matrix.to/#/@alice:example.org">Alice</a></p>',
          ),
          isNull,
        );
        // Pasted bare user URL becomes a card.
        expect(
          extractStandaloneMatrixLink(
            content: 'https://matrix.to/#/@alice:example.org',
            formattedBody: '<p><a href="https://matrix.to/#/@alice:example.org">https://matrix.to/#/@alice:example.org</a></p>',
          )?.target,
          isA<MatrixUserLinkTarget>(),
        );
      },
    );
  });
}
