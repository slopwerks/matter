import 'package:flutter_test/flutter_test.dart';
import 'package:matter/features/push/push_settings.dart';

void main() {
  Map<String, dynamic> settingsJson(String backend) => {
    'enabled': true,
    'gateway_url': 'https://push.example.org/_matrix/push/v1/notify',
    'app_id': 'matter',
    'backend': backend,
    'registration_id': 'id',
    'registrations': <dynamic>[],
  };

  test('every backend survives a JSON round trip', () {
    for (final backend in PushBackend.values) {
      final settings = PushSettings(
        enabled: true,
        gatewayUrl: 'https://push.example.org/_matrix/push/v1/notify',
        appId: 'matter',
        backend: backend,
        registrationId: 'id',
      );
      final restored = PushSettings.fromJson(settings.toJson());
      expect(restored.backend, backend);
      expect(restored.enabled, isTrue);
    }
  });

  test('sync parses from stored JSON and serializes back to sync', () {
    final settings = PushSettings(
      enabled: true,
      backend: PushBackend.sync,
      registrationId: 'local-id',
    );
    expect(PushSettings.fromJson(settingsJson('sync')).backend, PushBackend.sync);
    expect(PushSettings.fromJson(settings.toJson()).backend, PushBackend.sync);
  });

  test('unknown or legacy backend values fall back to android', () {
    for (final value in [null, '', 'carrier-pigeon']) {
      final json = settingsJson('android')..['backend'] = value;
      expect(PushSettings.fromJson(json).backend, PushBackend.android);
    }
  });
}