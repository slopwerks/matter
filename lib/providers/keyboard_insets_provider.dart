import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Keep the latest native state for chats added while another chat is mounted.
final keyboardInsetsProvider = StreamProvider<dynamic>((ref) {
  return const EventChannel('moe.aks.matter/keyboard_insets')
      .receiveBroadcastStream();
});
