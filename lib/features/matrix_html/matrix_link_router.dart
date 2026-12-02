import 'package:flutter/painting.dart' show InlineSpan, TextStyle;
import 'package:url_launcher/url_launcher.dart';

typedef MatrixLinkHandler = Future<void> Function(Uri uri);
typedef MatrixLinkSpanBuilder = InlineSpan? Function(
  MatrixLinkTarget target,
  String displayText,
  TextStyle style,
);

const matrixUserIdPatternSource =
    r'@[!-9;-~]+:(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+)(?::[0-9]{1,5})?';

const _matrixServerPatternSource =
    r'(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+)(?::[0-9]{1,5})?';

final _matrixUserIdPattern = RegExp('^$matrixUserIdPatternSource\$');
final _matrixRoomIdPattern = RegExp(
  '^![^:\\s/]+:$_matrixServerPatternSource\$',
);
final _matrixRoomAliasPattern = RegExp(
  '^#[^:\\s/]+:$_matrixServerPatternSource\$',
);
final _matrixPortPattern = RegExp(r':([0-9]{1,5})$');

bool _hasValidMatrixServerPort(String value) {
  final colonIndex = value.indexOf(':');
  if (colonIndex < 0) return false;
  final serverName = value.substring(colonIndex + 1);
  final port = _matrixPortPattern.firstMatch(serverName)?.group(1);
  return port == null || int.parse(port) <= 65535;
}

bool isMatrixUserId(String value) =>
    _matrixUserIdPattern.hasMatch(value) && _hasValidMatrixServerPort(value);

bool isMatrixRoomId(String value) =>
    _matrixRoomIdPattern.hasMatch(value) && _hasValidMatrixServerPort(value);

bool isMatrixRoomAlias(String value) =>
    _matrixRoomAliasPattern.hasMatch(value) && _hasValidMatrixServerPort(value);

bool isMatrixRoomIdOrAlias(String value) =>
    isMatrixRoomId(value) || isMatrixRoomAlias(value);

bool isMatrixEventId(String value) =>
    value.length > 1 &&
    value.startsWith(r'$') &&
    !RegExp(r'\s').hasMatch(value);

sealed class MatrixLinkTarget {
  Uri get uri;
  List<String> get via;
  String get fallbackLabel;
}

final class MatrixUserLinkTarget extends MatrixLinkTarget {
  final String userId;
  @override
  final List<String> via;
  @override
  final Uri uri;

  MatrixUserLinkTarget({
    required this.userId,
    this.via = const [],
    required this.uri,
  });

  @override
  String get fallbackLabel => userId;

  @override
  int get hashCode => Object.hash(userId, Object.hashAll(via), uri);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatrixUserLinkTarget &&
          userId == other.userId &&
          _listEquals(via, other.via) &&
          uri == other.uri;
}

final class MatrixRoomLinkTarget extends MatrixLinkTarget {
  final String roomIdOrAlias;
  @override
  final List<String> via;
  @override
  final Uri uri;

  MatrixRoomLinkTarget({
    required this.roomIdOrAlias,
    this.via = const [],
    required this.uri,
  });

  bool get isRoomId => roomIdOrAlias.startsWith('!');
  bool get isRoomAlias => roomIdOrAlias.startsWith('#');

  @override
  String get fallbackLabel => roomIdOrAlias;

  @override
  int get hashCode => Object.hash(roomIdOrAlias, Object.hashAll(via), uri);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatrixRoomLinkTarget &&
          roomIdOrAlias == other.roomIdOrAlias &&
          _listEquals(via, other.via) &&
          uri == other.uri;
}

final class MatrixEventLinkTarget extends MatrixLinkTarget {
  final String roomIdOrAlias;
  final String eventId;
  @override
  final List<String> via;
  @override
  final Uri uri;

  MatrixEventLinkTarget({
    required this.roomIdOrAlias,
    required this.eventId,
    this.via = const [],
    required this.uri,
  });

  @override
  String get fallbackLabel => '$roomIdOrAlias · $eventId';

  @override
  int get hashCode =>
      Object.hash(roomIdOrAlias, eventId, Object.hashAll(via), uri);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MatrixEventLinkTarget &&
          roomIdOrAlias == other.roomIdOrAlias &&
          eventId == other.eventId &&
          _listEquals(via, other.via) &&
          uri == other.uri;
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class MatrixLinkRouter {
  const MatrixLinkRouter();

  Future<void> open(Uri uri) async {
    if (matrixUserIdFromUri(uri) != null) return;
    if (!const {'http', 'https', 'mailto', 'matrix'}.contains(uri.scheme)) {
      return;
    }
    await launchUrl(uri, mode: LaunchMode.platformDefault);
  }
}

/// Parses `https://matrix.to/#/...` and `matrix:...` URIs into typed targets.
MatrixLinkTarget? parseMatrixLink(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if ((scheme == 'http' || scheme == 'https') &&
      uri.host.toLowerCase() == 'matrix.to') {
    return _parseMatrixToUri(uri);
  }
  if (scheme == 'matrix') {
    return _parseMatrixSchemeUri(uri);
  }
  return null;
}

MatrixLinkTarget? _parseMatrixToUri(Uri uri) {
  final fragment = uri.fragment;
  if (fragment.isEmpty) return null;

  final queryIndex = fragment.indexOf('?');
  final rawPath = queryIndex >= 0
      ? fragment.substring(0, queryIndex)
      : fragment;
  final rawQuery = queryIndex >= 0 ? fragment.substring(queryIndex + 1) : '';
  final trimmedPath = rawPath.replaceFirst(RegExp(r'^/+'), '');
  if (trimmedPath.isEmpty) return null;

  final rawSegments = trimmedPath
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (rawSegments.isEmpty || rawSegments.length > 2) return null;

  final segments = <String>[];
  for (final raw in rawSegments) {
    try {
      segments.add(Uri.decodeComponent(raw));
    } on FormatException {
      return null;
    }
  }

  final via = _parseViaList(rawQuery);
  final primary = segments[0];
  if (segments.length == 1) {
    if (isMatrixUserId(primary)) {
      return MatrixUserLinkTarget(userId: primary, via: via, uri: uri);
    }
    if (isMatrixRoomIdOrAlias(primary)) {
      return MatrixRoomLinkTarget(roomIdOrAlias: primary, via: via, uri: uri);
    }
    return null;
  }

  final secondary = segments[1];
  if (isMatrixRoomIdOrAlias(primary) && isMatrixEventId(secondary)) {
    return MatrixEventLinkTarget(
      roomIdOrAlias: primary,
      eventId: secondary,
      via: via,
      uri: uri,
    );
  }
  return null;
}

MatrixLinkTarget? _parseMatrixSchemeUri(Uri uri) {
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.length < 2) return null;

  final via = (uri.queryParametersAll['via'] ?? const <String>[])
      .map((value) => value.trim())
      .where((value) => value.isNotEmpty)
      .toList();

  final type = segments[0].toLowerCase();
  final identifier = segments[1];
  if ((type == 'u' || type == 'user') && segments.length == 2) {
    final userId = identifier.startsWith('@') ? identifier : '@$identifier';
    if (!isMatrixUserId(userId)) return null;
    return MatrixUserLinkTarget(userId: userId, via: via, uri: uri);
  }

  String? roomIdOrAlias;
  if (type == 'r' || type == 'room') {
    final alias = identifier.startsWith('#') ? identifier : '#$identifier';
    if (isMatrixRoomAlias(alias)) roomIdOrAlias = alias;
  } else if (type == 'roomid') {
    final roomId = identifier.startsWith('!') ? identifier : '!$identifier';
    if (isMatrixRoomId(roomId)) roomIdOrAlias = roomId;
  }
  if (roomIdOrAlias == null) return null;

  if (segments.length == 2) {
    return MatrixRoomLinkTarget(
      roomIdOrAlias: roomIdOrAlias,
      via: via,
      uri: uri,
    );
  }

  if (segments.length == 4) {
    final eventType = segments[2].toLowerCase();
    final rawEvent = segments[3];
    if (eventType == 'e' || eventType == 'event') {
      final eventId = rawEvent.startsWith(r'$') ? rawEvent : '\$$rawEvent';
      if (!isMatrixEventId(eventId)) return null;
      return MatrixEventLinkTarget(
        roomIdOrAlias: roomIdOrAlias,
        eventId: eventId,
        via: via,
        uri: uri,
      );
    }
  }
  return null;
}

List<String> _parseViaList(String rawQuery) {
  if (rawQuery.isEmpty) return const [];
  try {
    final parsed = Uri(query: rawQuery);
    return (parsed.queryParametersAll['via'] ?? const <String>[])
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
  } on FormatException {
    return const [];
  }
}

String? matrixUserIdFromUri(Uri uri) {
  final parsed = parseMatrixLink(uri);
  return parsed is MatrixUserLinkTarget ? parsed.userId : null;
}

String matrixMentionLabel(String userId, String? displayName) {
  final name = displayName?.trim();
  if (name == null || name.isEmpty || name == userId) return userId;
  return name.startsWith('@') ? name : '@$name';
}
