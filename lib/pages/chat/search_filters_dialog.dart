import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64Util;
import 'package:material_ui/material_ui.dart';

import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;

String messageSearchKindLabel(rust.MessageSearchKind kind) => switch (kind) {
  rust.MessageSearchKind.image => '图片',
  rust.MessageSearchKind.video => '视频',
  rust.MessageSearchKind.audio => '音频',
  rust.MessageSearchKind.file => '文件',
  rust.MessageSearchKind.link => '链接',
};

String _dateLabel(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

DateTime? _startDate(rust.MessageSearchFilters filters) =>
    filters.startTimestampMs == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch(filters.startTimestampMs!.toInt());

DateTime? _endDate(rust.MessageSearchFilters filters) {
  final timestamp = filters.endTimestampMs;
  if (timestamp == null) return null;
  final exclusive = DateTime.fromMillisecondsSinceEpoch(timestamp.toInt());
  return DateTime(exclusive.year, exclusive.month, exclusive.day - 1);
}

String messageSearchFiltersLabel(rust.MessageSearchFilters filters) => [
  if (filters.senderId != null) filters.senderId!,
  if (_startDate(filters) case final date?) '从 ${_dateLabel(date)}',
  if (_endDate(filters) case final date?) '至 ${_dateLabel(date)}',
  if (filters.kind case final kind?) messageSearchKindLabel(kind),
].join(' · ');

class SearchFiltersDialog extends ConsumerStatefulWidget {
  const SearchFiltersDialog({
    super.key,
    required this.filters,
    this.roomId,
    this.requireKind = false,
    this.showKind = true,
  });

  final rust.MessageSearchFilters filters;
  final String? roomId;
  final bool requireKind;
  final bool showKind;

  @override
  ConsumerState<SearchFiltersDialog> createState() =>
      _SearchFiltersDialogState();
}

class _SearchFiltersDialogState extends ConsumerState<SearchFiltersDialog> {
  final _formKey = GlobalKey<FormState>();
  late String _sender = widget.filters.senderId ?? '';
  late DateTime? _start = _startDate(widget.filters);
  late DateTime? _end = _endDate(widget.filters);
  late rust.MessageSearchKind? _kind =
      widget.filters.kind ??
      (widget.requireKind ? rust.MessageSearchKind.image : null);
  String? _dateError;

  Future<void> _pickDate(bool start) async {
    final first = DateTime(1970, 1, 2);
    final last = DateTime(2100, 12, 31);
    final selected = (start ? _start : _end) ?? DateTime.now();
    final initial = selected.isBefore(first)
        ? first
        : selected.isAfter(last)
        ? last
        : selected;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      helpText: start ? '开始日期（含当天）' : '结束日期（含当天）',
    );
    if (!mounted || date == null) return;
    setState(() {
      if (start) {
        _start = date;
      } else {
        _end = date;
      }
      _dateError = null;
    });
  }

  void _apply() {
    if (!_formKey.currentState!.validate()) return;
    if (_start != null && _end != null && _start!.isAfter(_end!)) {
      setState(() => _dateError = '结束日期不能早于开始日期');
      return;
    }
    final end = _end;
    Navigator.of(context).pop(
      rust.MessageSearchFilters(
        senderId: _sender.trim().isEmpty ? null : _sender.trim(),
        startTimestampMs: _start == null
            ? null
            : PlatformInt64Util.from(_start!.millisecondsSinceEpoch),
        endTimestampMs: end == null
            ? null
            : PlatformInt64Util.from(
                DateTime(
                  end.year,
                  end.month,
                  end.day + 1,
                ).millisecondsSinceEpoch,
              ),
        kind: _kind,
      ),
    );
  }

  String _dateButtonLabel(bool start) {
    final date = start ? _start : _end;
    return date == null
        ? (start ? '开始日期' : '结束日期')
        : '${start ? '从' : '至'} ${_dateLabel(date)}';
  }

  @override
  Widget build(BuildContext context) {
    final members = widget.roomId == null
        ? const <rust.Contact>[]
        : ref.watch(roomMembersProvider(widget.roomId!)).asData?.value ??
              const <rust.Contact>[];
    return AlertDialog(
      title: const Text('搜索筛选'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, constraints) => Autocomplete<rust.Contact>(
                    initialValue: TextEditingValue(text: _sender),
                    displayStringForOption: (member) => member.id,
                    optionsBuilder: (value) {
                      final query = value.text.trim().toLowerCase();
                      if (query.isEmpty) {
                        return const Iterable<rust.Contact>.empty();
                      }
                      return members
                          .where(
                            (member) =>
                                member.id.toLowerCase().contains(query) ||
                                member.name.toLowerCase().contains(query),
                          )
                          .take(20);
                    },
                    onSelected: (member) => _sender = member.id,
                    optionsViewBuilder: (context, select, options) => Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: 240,
                            maxWidth: constraints.maxWidth,
                          ),
                          child: ListView(
                            shrinkWrap: true,
                            children: [
                              for (final member in options)
                                ListTile(
                                  title: Text(member.name),
                                  subtitle: Text(member.id),
                                  onTap: () => select(member),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    fieldViewBuilder:
                        (context, controller, focusNode, onSubmitted) =>
                            TextFormField(
                              controller: controller,
                              focusNode: focusNode,
                              decoration: const InputDecoration(
                                labelText: '发送者',
                                hintText: '@user:example.org',
                                helperText: '输入完整 Matrix ID，或搜索房间成员',
                                helperMaxLines: 2,
                              ),
                              onChanged: (value) => _sender = value,
                              onFieldSubmitted: (_) => onSubmitted(),
                              validator: (value) {
                                final sender = value?.trim() ?? '';
                                return sender.isEmpty ||
                                        RegExp(r'^@[^\s:]+:[^\s]+$')
                                            .hasMatch(sender)
                                    ? null
                                    : '请输入完整的 Matrix ID';
                              },
                            ),
                  ),
                ),
                if (widget.showKind) ...[
                  const SizedBox(height: 16),
                  DropdownButtonFormField<rust.MessageSearchKind>(
                    initialValue: _kind,
                    decoration: const InputDecoration(labelText: '消息类型'),
                    items: [
                      if (!widget.requireKind)
                        const DropdownMenuItem(
                          value: null,
                          child: Text('全部类型'),
                        ),
                      for (final kind in rust.MessageSearchKind.values)
                        DropdownMenuItem(
                          value: kind,
                          child: Text(messageSearchKindLabel(kind)),
                        ),
                    ],
                    onChanged: (kind) => _kind = kind,
                  ),
                ],
                const SizedBox(height: 16),
                for (final start in [true, false])
                  Row(
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          icon: const Icon(Icons.calendar_today_outlined),
                          label: Text(_dateButtonLabel(start)),
                          onPressed: () => _pickDate(start),
                        ),
                      ),
                      IconButton(
                        tooltip: start ? '清除开始日期' : '清除结束日期',
                        icon: const Icon(Icons.close),
                        onPressed: (start ? _start : _end) == null
                            ? null
                            : () => setState(() {
                                if (start) {
                                  _start = null;
                                } else {
                                  _end = null;
                                }
                                _dateError = null;
                              }),
                      ),
                    ],
                  ),
                if (_dateError != null)
                  Text(
                    _dateError!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                const Text('日期按本地时区计算，包含开始和结束当天。关键词可留空。'),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _apply, child: const Text('应用')),
      ],
    );
  }
}
