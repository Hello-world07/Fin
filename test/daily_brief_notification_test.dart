import 'package:flutter_test/flutter_test.dart';
import 'package:personal_finance/src/data/repositories.dart';
import 'package:personal_finance/src/domain/enums.dart';

ReminderItem reminder(
  String name,
  DateTime dueAt, {
  ReminderStatus status = ReminderStatus.upcoming,
  String type = 'emi',
}) => ReminderItem(
  title: name,
  subtitle: '',
  dueAt: dueAt,
  status: status,
  entityType: type,
  entityId: 1,
  amountPaise: 120000,
);

void main() {
  final briefDate = DateTime(2026, 11, 29, 8);

  test('expanded brief lists active payments by due date', () {
    final content = dailyBriefNotificationContent(
      [
        reminder('Later loan', DateTime(2026, 12, 1)),
        reminder(
          'Paid loan',
          DateTime(2026, 11, 30),
          status: ReminderStatus.completed,
        ),
        reminder('Today loan', DateTime(2026, 11, 29)),
        reminder('Past loan', DateTime(2026, 11, 28)),
        reminder('Too far', DateTime(2026, 12, 6)),
      ],
      briefDate: briefDate,
      hideAmounts: false,
    );

    expect(content.body, contains('2 payments due this week'));
    expect(content.lines, hasLength(2));
    expect(content.lines.first, contains('29 Nov · EMI · Today loan'));
    expect(content.lines.last, contains('1 Dec · EMI · Later loan'));
    expect(content.lines.first, contains('₹1,200'));
  });

  test('privacy omits amounts from summary and expanded lines', () {
    final content = dailyBriefNotificationContent(
      [reminder('Friend', briefDate, type: 'money')],
      briefDate: briefDate,
      hideAmounts: true,
    );

    expect(content.body, contains('1 payment due'));
    expect(content.body, isNot(contains('₹')));
    expect(content.lines.single, contains('Money · Friend'));
    expect(content.lines.single, isNot(contains('₹')));
  });

  test('expanded brief caps lines and counts remaining payments', () {
    final content = dailyBriefNotificationContent(
      [for (var i = 0; i < 7; i++) reminder('Loan $i', briefDate)],
      briefDate: briefDate,
      hideAmounts: false,
    );

    expect(content.lines, hasLength(6));
    expect(content.lines.last, '2 more due this week');
  });
}
