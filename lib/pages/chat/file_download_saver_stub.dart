import 'dart:typed_data';

Future<bool> openDownloadedFile({
  required String filename,
  required Uint8List bytes,
  String? mimeType,
}) => throw UnsupportedError('Opening downloaded files is not supported.');

Future<bool> openCachedFile({
  required String path,
  required String filename,
  String? mimeType,
}) => throw UnsupportedError('Opening downloaded files is not supported.');

const supportsSaveAs = false;

Future<bool> saveDownloadedFile({
  required String filename,
  required Uint8List bytes,
  bool chooseLocation = false,
}) => throw UnsupportedError('Saving downloaded files is not supported.');

Future<bool> saveCachedFile({
  required String path,
  required String filename,
  bool chooseLocation = false,
}) => throw UnsupportedError('Saving downloaded files is not supported.');

Future<bool> saveDownloadedImage({
  required String filename,
  required Uint8List bytes,
  bool chooseLocation = false,
}) => throw UnsupportedError('Saving downloaded images is not supported.');
