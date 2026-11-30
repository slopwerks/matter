import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/neu_colors.dart';

@immutable
class ChatVisualSettings {
  final bool chatBlurEnabled;
  final bool progressiveBlurShaderEnabled;
  final bool progressiveBlurSigmaCapEnabled;
  final bool progressiveBlurAnisotropicEnabled;
  final bool progressiveBlurReducedFallbackEnabled;
  final bool imageBlurOptimizationEnabled;
  final bool shadowBlurOptimizationEnabled;
  final bool bubbleShadowsEnabled;
  final bool superellipseBorderEnabled;
  final bool bubbleGradientEnabled;
  final bool shortImageBlurredBackdropEnabled;
  final bool stickyAvatarsEnabled;
  final double stickerDisplayScale;
  final double imageDisplayScale;

  const ChatVisualSettings({
    this.chatBlurEnabled = true,
    this.progressiveBlurShaderEnabled = true,
    this.progressiveBlurSigmaCapEnabled = true,
    this.progressiveBlurAnisotropicEnabled = false,
    this.progressiveBlurReducedFallbackEnabled = true,
    this.imageBlurOptimizationEnabled = true,
    this.shadowBlurOptimizationEnabled = false,
    this.bubbleShadowsEnabled = true,
    this.superellipseBorderEnabled = true,
    this.bubbleGradientEnabled = true,
    this.shortImageBlurredBackdropEnabled = true,
    this.stickyAvatarsEnabled = true,
    this.stickerDisplayScale = 1.0,
    this.imageDisplayScale = 1.0,
  });

  ChatVisualSettings copyWith({
    bool? chatBlurEnabled,
    bool? progressiveBlurShaderEnabled,
    bool? progressiveBlurSigmaCapEnabled,
    bool? progressiveBlurAnisotropicEnabled,
    bool? progressiveBlurReducedFallbackEnabled,
    bool? imageBlurOptimizationEnabled,
    bool? shadowBlurOptimizationEnabled,
    bool? bubbleShadowsEnabled,
    bool? superellipseBorderEnabled,
    bool? bubbleGradientEnabled,
    bool? shortImageBlurredBackdropEnabled,
    bool? stickyAvatarsEnabled,
    double? stickerDisplayScale,
    double? imageDisplayScale,
  }) {
    return ChatVisualSettings(
      chatBlurEnabled: chatBlurEnabled ?? this.chatBlurEnabled,
      progressiveBlurShaderEnabled:
          progressiveBlurShaderEnabled ?? this.progressiveBlurShaderEnabled,
      progressiveBlurSigmaCapEnabled:
          progressiveBlurSigmaCapEnabled ?? this.progressiveBlurSigmaCapEnabled,
      progressiveBlurAnisotropicEnabled:
          progressiveBlurAnisotropicEnabled ??
          this.progressiveBlurAnisotropicEnabled,
      progressiveBlurReducedFallbackEnabled:
          progressiveBlurReducedFallbackEnabled ??
          this.progressiveBlurReducedFallbackEnabled,
      imageBlurOptimizationEnabled:
          imageBlurOptimizationEnabled ?? this.imageBlurOptimizationEnabled,
      shadowBlurOptimizationEnabled:
          shadowBlurOptimizationEnabled ?? this.shadowBlurOptimizationEnabled,
      bubbleShadowsEnabled: bubbleShadowsEnabled ?? this.bubbleShadowsEnabled,
      superellipseBorderEnabled:
          superellipseBorderEnabled ?? this.superellipseBorderEnabled,
      bubbleGradientEnabled:
          bubbleGradientEnabled ?? this.bubbleGradientEnabled,
      shortImageBlurredBackdropEnabled:
          shortImageBlurredBackdropEnabled ??
          this.shortImageBlurredBackdropEnabled,
      stickyAvatarsEnabled: stickyAvatarsEnabled ?? this.stickyAvatarsEnabled,
      stickerDisplayScale: stickerDisplayScale ?? this.stickerDisplayScale,
      imageDisplayScale: imageDisplayScale ?? this.imageDisplayScale,
    );
  }
}

class ChatVisualSettingsNotifier extends Notifier<ChatVisualSettings> {
  static const _stickerScaleKey = 'chat_visual_sticker_display_scale';
  static const _imageScaleKey = 'chat_visual_image_display_scale';
  bool _stickerScaleEdited = false;
  bool _imageScaleEdited = false;

  static double _clampMediaScale(double value) =>
      value.isFinite ? value.clamp(0.5, 2.0) : 1.0;

  static const _keys = {
    'chatBlurEnabled': 'chat_visual_chat_blur',
    'progressiveBlurShaderEnabled': 'chat_visual_progressive_shader',
    'progressiveBlurSigmaCapEnabled': 'chat_visual_progressive_sigma_cap',
    'progressiveBlurAnisotropicEnabled': 'chat_visual_progressive_anisotropic',
    'progressiveBlurReducedFallbackEnabled':
        'chat_visual_progressive_reduced_fallback',
    'imageBlurOptimizationEnabled': 'chat_visual_image_blur_optimization',
    'shadowBlurOptimizationEnabled': 'chat_visual_shadow_blur_optimization',
    'bubbleShadowsEnabled': 'chat_visual_bubble_shadows',
    'superellipseBorderEnabled': 'chat_visual_superellipse_border',
    'bubbleGradientEnabled': 'chat_visual_bubble_gradient',
    'shortImageBlurredBackdropEnabled': 'chat_visual_short_image_backdrop',
    'stickyAvatarsEnabled': 'chat_visual_sticky_avatars',
  };

  @override
  ChatVisualSettings build() {
    _restore();
    return const ChatVisualSettings();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    final current = state;
    state = current.copyWith(
      stickerDisplayScale: _stickerScaleEdited
          ? current.stickerDisplayScale
          : _clampMediaScale(prefs.getDouble(_stickerScaleKey) ?? 1.0),
      imageDisplayScale: _imageScaleEdited
          ? current.imageDisplayScale
          : _clampMediaScale(prefs.getDouble(_imageScaleKey) ?? 1.0),
      chatBlurEnabled: prefs.getBool(_keys['chatBlurEnabled']!) ?? true,
      progressiveBlurShaderEnabled:
          prefs.getBool(_keys['progressiveBlurShaderEnabled']!) ?? true,
      progressiveBlurSigmaCapEnabled:
          prefs.getBool(_keys['progressiveBlurSigmaCapEnabled']!) ?? true,
      progressiveBlurAnisotropicEnabled:
          prefs.getBool(_keys['progressiveBlurAnisotropicEnabled']!) ?? false,
      progressiveBlurReducedFallbackEnabled:
          prefs.getBool(_keys['progressiveBlurReducedFallbackEnabled']!) ??
          true,
      imageBlurOptimizationEnabled:
          prefs.getBool(_keys['imageBlurOptimizationEnabled']!) ?? true,
      shadowBlurOptimizationEnabled:
          prefs.getBool(_keys['shadowBlurOptimizationEnabled']!) ?? false,
      bubbleShadowsEnabled:
          prefs.getBool(_keys['bubbleShadowsEnabled']!) ?? true,
      superellipseBorderEnabled:
          prefs.getBool(_keys['superellipseBorderEnabled']!) ?? true,
      bubbleGradientEnabled:
          prefs.getBool(_keys['bubbleGradientEnabled']!) ?? true,
      shortImageBlurredBackdropEnabled:
          prefs.getBool(_keys['shortImageBlurredBackdropEnabled']!) ?? true,
      stickyAvatarsEnabled:
          prefs.getBool(_keys['stickyAvatarsEnabled']!) ?? true,
    );
  }

  Future<void> setChatBlurEnabled(bool value) =>
      _set((settings) => settings.copyWith(chatBlurEnabled: value));

  Future<void> setProgressiveBlurShaderEnabled(bool value) => _set(
    (settings) => settings.copyWith(progressiveBlurShaderEnabled: value),
  );

  Future<void> setProgressiveBlurSigmaCapEnabled(bool value) => _set(
    (settings) => settings.copyWith(progressiveBlurSigmaCapEnabled: value),
  );

  Future<void> setProgressiveBlurAnisotropicEnabled(bool value) => _set(
    (settings) => settings.copyWith(progressiveBlurAnisotropicEnabled: value),
  );

  Future<void> setProgressiveBlurReducedFallbackEnabled(bool value) => _set(
    (settings) =>
        settings.copyWith(progressiveBlurReducedFallbackEnabled: value),
  );

  Future<void> setImageBlurOptimizationEnabled(bool value) => _set(
    (settings) => settings.copyWith(imageBlurOptimizationEnabled: value),
  );

  Future<void> setShadowBlurOptimizationEnabled(bool value) => _set(
    (settings) => settings.copyWith(shadowBlurOptimizationEnabled: value),
  );

  Future<void> setBubbleShadowsEnabled(bool value) =>
      _set((settings) => settings.copyWith(bubbleShadowsEnabled: value));

  Future<void> setSuperellipseBorderEnabled(bool value) =>
      _set((settings) => settings.copyWith(superellipseBorderEnabled: value));

  Future<void> setBubbleGradientEnabled(bool value) =>
      _set((settings) => settings.copyWith(bubbleGradientEnabled: value));

  Future<void> setShortImageBlurredBackdropEnabled(bool value) => _set(
    (settings) => settings.copyWith(shortImageBlurredBackdropEnabled: value),
  );

  Future<void> setStickyAvatarsEnabled(bool value) =>
      _set((settings) => settings.copyWith(stickyAvatarsEnabled: value));

  Future<void> setStickerDisplayScale(double value) async {
    _stickerScaleEdited = true;
    final scale = _clampMediaScale(value);
    state = state.copyWith(stickerDisplayScale: scale);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_stickerScaleKey, scale);
  }

  Future<void> setImageDisplayScale(double value) async {
    _imageScaleEdited = true;
    final scale = _clampMediaScale(value);
    state = state.copyWith(imageDisplayScale: scale);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_imageScaleKey, scale);
  }

  Future<void> resetMediaDisplayScales() async {
    await Future.wait([setStickerDisplayScale(1.0), setImageDisplayScale(1.0)]);
  }

  Future<void> _set(
    ChatVisualSettings Function(ChatVisualSettings) update,
  ) async {
    final next = update(state);
    state = next;
    final prefs = await SharedPreferences.getInstance();
    for (final entry in _keys.entries) {
      final value = switch (entry.key) {
        'chatBlurEnabled' => next.chatBlurEnabled,
        'progressiveBlurShaderEnabled' => next.progressiveBlurShaderEnabled,
        'progressiveBlurSigmaCapEnabled' => next.progressiveBlurSigmaCapEnabled,
        'progressiveBlurAnisotropicEnabled' =>
          next.progressiveBlurAnisotropicEnabled,
        'progressiveBlurReducedFallbackEnabled' =>
          next.progressiveBlurReducedFallbackEnabled,
        'imageBlurOptimizationEnabled' => next.imageBlurOptimizationEnabled,
        'shadowBlurOptimizationEnabled' => next.shadowBlurOptimizationEnabled,
        'bubbleShadowsEnabled' => next.bubbleShadowsEnabled,
        'superellipseBorderEnabled' => next.superellipseBorderEnabled,
        'bubbleGradientEnabled' => next.bubbleGradientEnabled,
        'shortImageBlurredBackdropEnabled' =>
          next.shortImageBlurredBackdropEnabled,
        'stickyAvatarsEnabled' => next.stickyAvatarsEnabled,
        _ => true,
      };
      await prefs.setBool(entry.value, value);
    }
  }
}

final chatVisualSettingsProvider =
    NotifierProvider<ChatVisualSettingsNotifier, ChatVisualSettings>(
      ChatVisualSettingsNotifier.new,
    );

/// Place above the Navigator so pushed routes and overlays share live settings.
class ChatVisualSettingsRoot extends ConsumerWidget {
  const ChatVisualSettingsRoot({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ChatVisualSettingsScope(
      settings: ref.watch(chatVisualSettingsProvider),
      child: child,
    );
  }
}

class ChatVisualSettingsScope extends InheritedWidget {
  final ChatVisualSettings settings;

  const ChatVisualSettingsScope({
    super.key,
    required this.settings,
    required super.child,
  });

  static ChatVisualSettings of(BuildContext context) {
    return maybeOf(context) ?? const ChatVisualSettings();
  }

  static ChatVisualSettings? maybeOf(BuildContext context) {
    final settings = context
        .dependOnInheritedWidgetOfExactType<ChatVisualSettingsScope>()
        ?.settings;
    if (!context.isMaterial) return settings;
    return (settings ?? const ChatVisualSettings()).copyWith(
      chatBlurEnabled: false,
      superellipseBorderEnabled: false,
      bubbleShadowsEnabled: false,
      bubbleGradientEnabled: false,
      shortImageBlurredBackdropEnabled: false,
    );
  }

  @override
  bool updateShouldNotify(ChatVisualSettingsScope oldWidget) =>
      settings != oldWidget.settings;
}
