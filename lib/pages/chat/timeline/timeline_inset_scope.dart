import 'package:material_ui/material_ui.dart';

/// Timeline geometry changes independently of message contents during a drag.
class TimelineInsetScope extends InheritedWidget {
  const TimelineInsetScope({
    super.key,
    required this.inset,
    required super.child,
  });

  final ValueNotifier<double> inset;

  static ValueNotifier<double>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TimelineInsetScope>()?.inset;

  @override
  bool updateShouldNotify(TimelineInsetScope oldWidget) =>
      inset != oldWidget.inset;
}
