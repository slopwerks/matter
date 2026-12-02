import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';

Future<bool> openDownloadedFile({
  required String filename,
  required Uint8List bytes,
  String? mimeType,
}) => saveDownloadedFile(filename: filename, bytes: bytes);

Future<bool> openCachedFile({
  required String path,
  required String filename,
  String? mimeType,
}) =>
    throw UnsupportedError('Opening cached file path is not supported on web.');

const supportsSaveAs = false;

Future<bool> saveDownloadedFile({
  required String filename,
  required Uint8List bytes,
  bool chooseLocation = false,
}) async {
  final location = await getSaveLocation(suggestedName: filename);
  if (location == null) return false;
  await XFile.fromData(
    bytes,
    name: filename,
    mimeType: 'application/octet-stream',
  ).saveTo(location.path);
  return true;
}

Future<bool> saveCachedFile({
  required String path,
  required String filename,
  bool chooseLocation = false,
}) =>
    throw UnsupportedError('Saving cached file path is not supported on web.');

Future<bool> saveDownloadedImage({
  required String filename,
  required Uint8List bytes,
  bool chooseLocation = false,
}) => saveDownloadedFile(
  filename: filename,
  bytes: bytes,
  chooseLocation: chooseLocation,
);
