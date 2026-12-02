import 'package:material_ui/material_ui.dart';

import '../../../features/markdown/markdown_format_toolbar.dart';
import '../../../providers/chat_visual_settings_provider.dart';
import '../../../theme/neu_colors.dart';
import '../../../theme/material_theme.dart';
import '../../../widgets/neu_decoration.dart';
import 'linux_ime_scope.dart';

/// Inline editor presentation. The host owns focus, keyboard handling, drafts
/// and the keyed send-flight boundary wrapped around this widget.
class ComposerTextField extends StatelessWidget {
  const ComposerTextField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.expanded,
    required this.compact,
    required this.readOnly,
    required this.onTap,
    this.onPaste,
    this.onContentInserted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool expanded;
  final bool compact;
  final bool readOnly;
  final VoidCallback onTap;
  final ValueChanged<EditableTextState>? onPaste;

  /// Receives images inserted through the on-screen keyboard (IME stickers,
  /// GIF panels and clipboard history).
  final ValueChanged<KeyboardInsertedContent>? onContentInserted;

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final material = context.isMaterial;
    return Container(
      constraints: BoxConstraints(
        minHeight: expanded
            ? (compact ? 80 : 96)
            : (material ? kMinInteractiveDimension : 44),
        maxHeight: expanded
            ? (MediaQuery.sizeOf(context).height * .3).clamp(
                compact ? 80.0 : 96.0,
                240.0,
              )
            : 120,
      ),
      decoration: expanded || material
          ? null
          : NeuDecoration(
              colors: colors,
              superellipseEnabled: ChatVisualSettingsScope.of(context)
                  .superellipseBorderEnabled,
              depth: NeuDepth.pressed,
              radius: NeuRadius.content,
              intensity: .85,
              borderColor: focusNode.hasFocus ? colors.accent : null,
            ),
      child: Align(
        alignment: Alignment.center,
        heightFactor: 1,
        child: LinuxImeScope(
          controller: controller,
          focusNode: focusNode,
          readOnly: readOnly,
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            readOnly: readOnly,
            contentInsertionConfiguration: onContentInserted == null
                ? null
                : ContentInsertionConfiguration(
                    onContentInserted: onContentInserted!,
                  ),
            textAlignVertical: TextAlignVertical.center,
            contextMenuBuilder: (context, editable) =>
                markdownSelectionContextMenuBuilder(
                  context,
                  editable,
                  onPaste: onPaste == null ? null : () => onPaste!(editable),
                ),
            style: Theme.of(context).textTheme.bodyLarge,
            cursorColor: colors.accent,
            decoration: InputDecoration(
              hintText: '消息',
              hintStyle: Theme.of(context).textTheme.bodyLarge
                  ?.copyWith(color: colors.textTertiary),
              filled: expanded || material ? false : null,
              contentPadding: EdgeInsets.symmetric(
                horizontal: expanded ? 8 : (material ? 2 : 14),
                vertical: expanded ? 6 : (material ? 12 : 11),
              ),
              border: material && !expanded
                  ? const OutlineInputBorder(
                      borderRadius: materialComposerRadius,
                      borderSide: BorderSide.none,
                    )
                  : InputBorder.none,
              enabledBorder: material && !expanded
                  ? const OutlineInputBorder(
                      borderRadius: materialComposerRadius,
                      borderSide: BorderSide.none,
                    )
                  : InputBorder.none,
              focusedBorder: material && !expanded
                  ? const OutlineInputBorder(
                      borderRadius: materialComposerRadius,
                      borderSide: BorderSide.none,
                    )
                  : InputBorder.none,
              isDense: true,
            ),
            minLines: 1,
            maxLines: null,
            textInputAction: TextInputAction.newline,
            keyboardType: TextInputType.multiline,
            onTap: onTap,
          ),
        ),
      ),
    );
  }
}
