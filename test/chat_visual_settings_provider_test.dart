import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _stickerKey = 'chat_visual_sticker_display_scale';
const _imageKey = 'chat_visual_image_display_scale';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('media scales default to 100% and copy independently', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final defaults = container.read(chatVisualSettingsProvider);
    expect(defaults.stickerDisplayScale, 1.0);
    expect(defaults.imageDisplayScale, 1.0);
    expect(defaults.copyWith(stickerDisplayScale: 1.4).imageDisplayScale, 1.0);
    expect(defaults.copyWith(imageDisplayScale: 0.7).stickerDisplayScale, 1.0);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(chatVisualSettingsProvider).stickerDisplayScale, 1.0);
    expect(container.read(chatVisualSettingsProvider).imageDisplayScale, 1.0);
  });

  test(
    'media edits persist independently and preserve visual toggles',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(chatVisualSettingsProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await notifier.setBubbleGradientEnabled(false);
      await notifier.setStickerDisplayScale(1.4);
      expect(container.read(chatVisualSettingsProvider).imageDisplayScale, 1.0);
      await notifier.setImageDisplayScale(0.7);
      expect(
        container.read(chatVisualSettingsProvider).stickerDisplayScale,
        1.4,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble(_stickerKey), 1.4);
      expect(prefs.getDouble(_imageKey), 0.7);
      expect(prefs.getBool('chat_visual_bubble_gradient'), isFalse);

      final restored = ProviderContainer();
      addTearDown(restored.dispose);
      restored.read(chatVisualSettingsProvider);
      await Future<void>.delayed(Duration.zero);
      expect(
        restored.read(chatVisualSettingsProvider).stickerDisplayScale,
        1.4,
      );
      expect(restored.read(chatVisualSettingsProvider).imageDisplayScale, 0.7);
      expect(
        restored.read(chatVisualSettingsProvider).bubbleGradientEnabled,
        isFalse,
      );

      await notifier.resetMediaDisplayScales();
      final reset = container.read(chatVisualSettingsProvider);
      expect(reset.stickerDisplayScale, 1.0);
      expect(reset.imageDisplayScale, 1.0);
      expect(reset.bubbleGradientEnabled, isFalse);
      expect(prefs.getDouble(_stickerKey), 1.0);
      expect(prefs.getDouble(_imageKey), 1.0);
    },
  );

  test('media setters clamp bounds and normalize nonfinite inputs', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(chatVisualSettingsProvider.notifier);
    for (final (input, expected) in [
      (-1.0, 0.5),
      (3.0, 2.0),
      (double.nan, 1.0),
      (double.infinity, 1.0),
      (double.negativeInfinity, 1.0),
    ]) {
      await notifier.setStickerDisplayScale(input);
      await notifier.setImageDisplayScale(input);
      final settings = container.read(chatVisualSettingsProvider);
      expect(settings.stickerDisplayScale, expected);
      expect(settings.imageDisplayScale, expected);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble(_stickerKey), expected);
      expect(prefs.getDouble(_imageKey), expected);
    }
  });

  test('restore clamps persisted media scales', () async {
    for (final (sticker, image, expectedSticker, expectedImage) in [
      (0.1, 8.0, 0.5, 2.0),
      (double.nan, double.infinity, 1.0, 1.0),
    ]) {
      SharedPreferences.setMockInitialValues({
        _stickerKey: sticker,
        _imageKey: image,
      });
      final container = ProviderContainer();
      container.read(chatVisualSettingsProvider);
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(chatVisualSettingsProvider).stickerDisplayScale,
        expectedSticker,
      );
      expect(
        container.read(chatVisualSettingsProvider).imageDisplayScale,
        expectedImage,
      );
      container.dispose();
    }
  });

  test(
    'late restore preserves immediate media edit and restores other scale',
    () async {
      SharedPreferences.setMockInitialValues({
        _stickerKey: 0.6,
        _imageKey: 1.8,
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container
          .read(chatVisualSettingsProvider.notifier)
          .setStickerDisplayScale(1.3);
      expect(
        container.read(chatVisualSettingsProvider).stickerDisplayScale,
        1.3,
      );
      expect(container.read(chatVisualSettingsProvider).imageDisplayScale, 1.8);
    },
  );

  test('immediate media reset wins over persisted values', () async {
    SharedPreferences.setMockInitialValues({_stickerKey: 0.6, _imageKey: 1.8});
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container
        .read(chatVisualSettingsProvider.notifier)
        .resetMediaDisplayScales();
    expect(container.read(chatVisualSettingsProvider).stickerDisplayScale, 1.0);
    expect(container.read(chatVisualSettingsProvider).imageDisplayScale, 1.0);
  });

  test('disposing before restore or persistence completes is safe', () async {
    final container = ProviderContainer();
    final edit = container
        .read(chatVisualSettingsProvider.notifier)
        .setImageDisplayScale(1.5);
    container.dispose();
    await edit;
    await Future<void>.delayed(Duration.zero);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble(_imageKey), 1.5);
  });
}
