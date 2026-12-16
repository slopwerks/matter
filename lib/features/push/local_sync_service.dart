/// Android-only local sync foreground service. The web build has no
/// foreground service, so it uses the stub.
export 'local_sync_service_stub.dart'
    if (dart.library.io) 'local_sync_service_io.dart';
