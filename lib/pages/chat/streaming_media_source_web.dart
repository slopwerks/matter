import 'package:media_kit/media_kit.dart';

import 'media_preparation.dart';
import 'prepared_media_source.dart';

Future<PreparedMediaSource> prepareStreamingMediaSource(
  Uri url,
  String filename, {
  Map<String, String> httpHeaders = const {},
  required MediaPreparation preparation,
}) async {
  preparation.throwIfCancelled();
  // Browser video elements cannot attach the Matrix Authorization header.
  if (httpHeaders.isNotEmpty) {
    return prepareRemoteMediaSource(
      url,
      filename,
      httpHeaders: httpHeaders,
      preparation: preparation,
    );
  }
  return PreparedMediaSource(
    media: Media(url.toString()),
    cleanup: () async {},
  );
}
