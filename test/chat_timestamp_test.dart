import 'package:flutter_test/flutter_test.dart';
import 'package:matter/pages/chat/chat_timestamp.dart';

void main() {
  String timestamp(DateTime value) => value.millisecondsSinceEpoch.toString();

  test('formats message time in the device local timezone', () {
    final localTime = DateTime(2026, 6, 13, 21, 7);

    expect(formatMessageTime(timestamp(localTime)), '21:07');
  });

  test('uses calendar-day labels for date separators', () {
    final now = DateTime(2026, 6, 13, 12);

    expect(formatChatDate(timestamp(DateTime(2026, 6, 13)), now: now), '今天');
    expect(formatChatDate(timestamp(DateTime(2026, 6, 12)), now: now), '昨天');
    expect(formatChatDate(timestamp(DateTime(2026, 6, 10)), now: now), '6月10日');
    expect(
      formatChatDate(timestamp(DateTime(2025, 12, 31)), now: now),
      '2025年12月31日',
    );
  });

  test('creates a stable key for each local calendar day', () {
    expect(
      chatDateKey(timestamp(DateTime(2026, 6, 13, 0, 1))),
      chatDateKey(timestamp(DateTime(2026, 6, 13, 23, 59))),
    );
    expect(
      chatDateKey(timestamp(DateTime(2026, 6, 12, 23, 59))),
      isNot(chatDateKey(timestamp(DateTime(2026, 6, 13, 0, 1)))),
    );
  });

  test('formatChatListTime shows clock time for today', () {
    final now = DateTime(2026, 6, 13, 12);
    final localTime = DateTime(2026, 6, 13, 9, 5);

    expect(formatChatListTime(timestamp(localTime), now: now), '09:05');
  });

  test('formatChatListTime uses calendar labels for older days', () {
    final now = DateTime(2026, 6, 13, 12);

    expect(
      formatChatListTime(timestamp(DateTime(2026, 6, 12)), now: now),
      '昨天',
    );
    expect(
      formatChatListTime(timestamp(DateTime(2026, 6, 10)), now: now),
      '6/10',
    );
    expect(
      formatChatListTime(timestamp(DateTime(2025, 12, 31)), now: now),
      '2025/12/31',
    );
  });

  test('timestamp helpers pass through invalid values unchanged', () {
    expect(formatMessageTime('not-a-number'), 'not-a-number');
    expect(formatChatDate('not-a-number'), 'not-a-number');
    expect(formatChatListTime('not-a-number'), 'not-a-number');
    expect(chatDateKey('not-a-number'), 'not-a-number');
  });
}
