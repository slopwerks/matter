import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:matter/providers/keyboard_insets_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a second chat immediately receives the current native state', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('moe.aks.matter/keyboard_insets');
    var listens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listen') listens++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final first = container.listen(keyboardInsetsProvider, (_, _) {});
    addTearDown(first.close);
    await Future<void>.delayed(Duration.zero);
    const state = {'animating': false, 'height': 180};
    messenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeSuccessEnvelope(state),
      (_) {},
    );
    await container.read(keyboardInsetsProvider.future);
    dynamic secondState;
    final second = container.listen(
      keyboardInsetsProvider,
      (_, value) => secondState = value.asData?.value,
      fireImmediately: true,
    );
    addTearDown(second.close);
    expect(secondState, state);
    expect(
      listens,
      1,
      reason: 'the second chat shares the existing native subscription',
    );
  });
}
