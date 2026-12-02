import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matter/pages/chat/attachment_media_utils.dart';
import 'package:matter/pages/chat/attachment_media_draft.dart';
import 'package:matter/pages/chat/composer_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pasteboard = MethodChannel('pasteboard');
  const native = MethodChannel('moe.aks.matter/clipboard');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    directory = await Directory.systemTemp.createTemp('matter-clipboard-');
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(pasteboard, null);
    messenger.setMockMethodCallHandler(native, null);
    debugDefaultTargetPlatformOverride = null;
    await directory.delete(recursive: true);
  });

  test('text clipboard falls through without attachments', () async {
    messenger.setMockMethodCallHandler(
      pasteboard,
      (call) async => call.method == 'files' ? <String>[] : null,
    );
    expect(await readClipboardAttachments(), isEmpty);
  });

  test(
    'file MIME uses signatures and preserves multiple copied files',
    () async {
      final image = File('${directory.path}/renamed.txt');
      await image.writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10]);
      final pdf = File('${directory.path}/document');
      await pdf.writeAsString('%PDF-1.7');
      messenger.setMockMethodCallHandler(pasteboard, (call) async {
        expect(call.method, 'files');
        return [
          image.uri.toString(),
          image.path,
          pdf.path,
          image.uri.toString(),
        ];
      });
      final files = await readClipboardAttachments();
      expect(files.map((file) => file.mimeType), [
        'image/png',
        'application/pdf',
      ]);
      expect(files.first.path, image.path);
    },
  );

  test('copied text file remains an attachment', () async {
    final text = File('${directory.path}/notes.txt');
    await text.writeAsString('notes');
    messenger.setMockMethodCallHandler(pasteboard, (_) async => [text.path]);
    final files = await readClipboardAttachments();
    expect(files.single.mimeType, 'text/plain');
  });

  test('directories are rejected instead of pasted as text', () async {
    messenger.setMockMethodCallHandler(
      pasteboard,
      (_) async => [directory.path],
    );
    expect(readClipboardAttachments(), throwsStateError);
  });

  test('oversized copied files are rejected before buffering', () async {
    final file = File('${directory.path}/large.bin');
    final handle = await file.open(mode: FileMode.write);
    await handle.truncate(attachmentMaxBufferedBytes + 1);
    await handle.close();
    messenger.setMockMethodCallHandler(pasteboard, (_) async => [file.path]);
    expect(readClipboardAttachments(), throwsStateError);
  });

  test(
    'native read failures are surfaced rather than falling back to text',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(native, (_) async {
        throw PlatformException(code: 'clipboard_read_failed');
      });
      expect(readClipboardAttachments(), throwsA(isA<PlatformException>()));
    },
  );

  test('native MIME is preserved ahead of a misleading filename extension', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
      native,
      (_) async => [
        {
          'name': 'report.docx',
          'mime': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
          'bytes': Uint8List.fromList([0x50, 0x4b, 0x03, 0x04]),
        },
      ],
    );
    final files = await readClipboardAttachments();
    expect(
      files.single.mimeType,
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    );
  });

  test('keyboard image content becomes a staged image attachment', () {
    final files = insertedContentFiles(
      KeyboardInsertedContent(
        mimeType: 'image/png',
        uri: 'content://com.keyboard/image/1',
        data: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      ),
    );
    expect(files, hasLength(1));
    expect(files.single.mimeType, 'image/png');
    expect(files.single.name, endsWith('.png'));
  });

  test('keyboard images inserted back to back get distinct identities', () {
    XFile insert(int byte) => insertedContentFiles(
      KeyboardInsertedContent(
        mimeType: 'image/png',
        uri: 'content://com.keyboard/image/$byte',
        data: Uint8List.fromList([byte]),
      ),
    ).single;

    expect(insert(1).path, isNot(insert(2).path));
  });

  test('keyboard images with octet-stream still detect their type', () {
    final files = insertedContentFiles(
      KeyboardInsertedContent(
        mimeType: 'application/octet-stream',
        uri: 'content://com.keyboard/image/3',
        data: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      ),
    );
    expect(files.single.mimeType, 'image/png');
  });

  for (final format in ['webp', 'heic', 'avif']) {
    final header = Uint8List.fromList(
      format == 'webp'
          ? [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits]
          : [0, 0, 0, 24, ...'ftyp'.codeUnits, ...format.codeUnits],
    );
    test(
      'generic native and keyboard MIME detects $format without a filename',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        messenger.setMockMethodCallHandler(
          native,
          (_) async => [
            {
              'name': 'clipboard_image',
              'mime': 'application/octet-stream',
              'bytes': header,
            },
          ],
        );
        final files = await readClipboardAttachments();
        expect(files.single.mimeType, 'image/$format');
        final ime = insertedContentFiles(
          KeyboardInsertedContent(
            mimeType: 'application/octet-stream',
            uri: 'content://keyboard/1',
            data: header,
          ),
        );
        expect(ime.single.mimeType, 'image/$format');
      },
    );
  }

  test('keyboard text and dataless content stage nothing', () {
    expect(
      insertedContentFiles(
        KeyboardInsertedContent(
          mimeType: 'text/plain',
          uri: 'content://com.keyboard/text/1',
          data: Uint8List.fromList([104, 105]),
        ),
      ),
      isEmpty,
    );
    expect(
      insertedContentFiles(
        KeyboardInsertedContent(
          mimeType: 'image/png',
          uri: 'content://com.keyboard/image/2',
        ),
      ),
      isEmpty,
    );
  });

  test('android data-URI paste infers MIME and extension', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
      native,
      (_) async => [
        {
          'name': 'clipboard_image',
          'mime': null,
          'bytes': Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        },
      ],
    );
    final files = await readClipboardAttachments();
    expect(files.single.mimeType, 'image/png');
    expect(files.single.name, endsWith('.png'));
    expect(files.single.name, contains('clipboard_image'));
  });

  test('successive native reads have distinct cache identities', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    var reads = 0;
    messenger.setMockMethodCallHandler(
      native,
      (_) async => [
        {
          'name': 'clipboard_image',
          'mime': 'image/png',
          'bytes': Uint8List.fromList([++reads]),
        },
      ],
    );
    final first = (await readClipboardAttachments()).single;
    final second = (await readClipboardAttachments()).single;
    expect(first.path, isNot(second.path));
    final draft = AttachmentMediaDraft();
    addTearDown(draft.dispose);
    draft.addItems([draft.forFile(first), draft.forFile(second)]);
    expect(draft.selected, hasLength(2));
    expect(await draft.selected.last.file!.readAsBytes(), [2]);
    expect(await first.readAsBytes(), [1]);
    expect(await second.readAsBytes(), [2]);
  });

  test(
    'partial native response keeps files and forwards the warning',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(
        native,
        (_) async => {
          'files': [
            {
              'name': 'a.png',
              'mime': 'image/png',
              'bytes': Uint8List.fromList([1]),
            },
          ],
          'warnings': ['无法读取第二个文件'],
        },
      );
      final warnings = <String>[];
      final files = await readClipboardAttachments(onWarning: warnings.add);
      expect(await files.single.readAsBytes(), [1]);
      expect(files.single.mimeType, 'image/png');
      expect(warnings.single, contains('无法读取第二个文件'));
    },
  );

  test('same-named native files keep distinct identities', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
      native,
      (_) async => [
        {
          'name': 'photo.png',
          'mime': 'image/png',
          'bytes': Uint8List.fromList([1]),
        },
        {
          'name': 'photo.png',
          'mime': 'image/png',
          'bytes': Uint8List.fromList([2]),
        },
      ],
    );
    final files = await readClipboardAttachments();
    expect(files, hasLength(2));
    expect(files.map((file) => file.path).toSet(), hasLength(2));
  });

  test('iOS native reads avoid the extra image clipboard fallback', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    var imageReads = 0;
    messenger.setMockMethodCallHandler(native, (_) async => []);
    messenger.setMockMethodCallHandler(pasteboard, (call) async {
      if (call.method == 'image') imageReads++;
      return Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]);
    });
    expect(await readClipboardAttachments(), isEmpty);
    expect(imageReads, 0);
  });

  test('image clipboard still produces an image attachment', () async {
    messenger.setMockMethodCallHandler(
      pasteboard,
      (call) async => call.method == 'files'
          ? <String>[]
          : Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
    );
    final files = await readClipboardAttachments();
    expect(files.single.mimeType, 'image/png');
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test(
      'native $platform payload preserves video MIME and file bytes',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        messenger.setMockMethodCallHandler(
          native,
          (call) async => [
            {
              'name': 'recording.mp4',
              'mime': 'video/mp4',
              'bytes': Uint8List.fromList([1, 2, 3]),
            },
            {
              'name': 'data.bin',
              'mime': 'application/octet-stream',
              'bytes': Uint8List.fromList([4]),
            },
          ],
        );
        final files = await readClipboardAttachments();
        expect(
          classifyAttachmentMime(files.first.mimeType),
          AttachmentMediaKind.video,
        );
        expect(await files.first.readAsBytes(), [1, 2, 3]);
        expect(
          classifyAttachmentMime(files.last.mimeType),
          AttachmentMediaKind.file,
        );
      },
    );
  }
}
