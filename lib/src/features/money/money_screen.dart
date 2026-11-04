import 'dart:async';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/formatters.dart';
import '../../core/app_theme.dart';
import '../../core/providers.dart';
import '../../data/database.dart';
import '../../data/repositories.dart';
import '../../domain/enums.dart';
import '../../domain/reminder_schedule.dart';
import '../reminders/section_reminders_sheet.dart';
import '../../domain/due_status.dart';
import '../../shared/async_view.dart';
import '../../shared/calculator_sheet.dart';
import '../../shared/empty_state.dart';
import '../../shared/forms.dart';
import '../../shared/finance_form_widgets.dart';
import '../../shared/finance_display_widgets.dart';
import '../../shared/notched_navigation_bar.dart';

class MoneyScreen extends ConsumerStatefulWidget {
  const MoneyScreen({super.key});

  @override
  ConsumerState<MoneyScreen> createState() => _MoneyScreenState();
}

enum _MoneyFilter { all, unpaid, partial, overdue, settled }

enum _MoneyRowAction { edit, repayment, pay, add, history, delete }

String _moneyPhoneKey(String name) =>
    'money.phone.${name.trim().toLowerCase()}';
String _moneyUpiKey(String name) => 'money.upi.${name.trim().toLowerCase()}';
String _moneyRemindedKey(int id) => 'money.reminded.$id';

String _moneyPersonKey(String name, String? tag) =>
    '${name.trim().toLowerCase()}|${tag?.trim().toLowerCase() ?? ''}';

String _moneyPersonSettingName(String name, String? tag) =>
    tag == null || tag.trim().isEmpty ? name : '${name.trim()}|${tag.trim()}';

String? _upiIdError(String? value) {
  final id = value?.trim() ?? '';
  if (id.isEmpty) return 'Enter the payee UPI ID';
  if (!RegExp(r'^[A-Za-z0-9._-]+@[A-Za-z0-9._-]+$').hasMatch(id)) {
    return 'Use a UPI ID such as name@bank';
  }
  return null;
}

Uri buildMoneyUpiUri({
  required String upiId,
  required String payeeName,
  required int amountPaise,
}) {
  if (_upiIdError(upiId) != null || amountPaise <= 0) {
    throw ArgumentError('A valid UPI ID and positive amount are required.');
  }
  return Uri(
    scheme: 'upi',
    host: 'pay',
    queryParameters: {
      'pa': upiId.trim(),
      'pn': displayName(payeeName),
      'am': (amountPaise / 100).toStringAsFixed(2),
      'cu': 'INR',
      'tn': 'Money repayment',
    },
  );
}

String _moneyReminderMessage(MoneyRecordDetail detail, {int? amountPaise}) {
  final record = detail.record;
  final amount = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '₹',
    decimalDigits:
        (amountPaise ?? detail.summary.remainingAmountPaise) % 100 == 0 ? 0 : 2,
  ).format((amountPaise ?? detail.summary.remainingAmountPaise) / 100);
  final date = record.dueDate == null
      ? null
      : DateFormat('dd MMM').format(record.dueDate!);
  final overdue =
      record.dueDate != null &&
      DateUtils.dateOnly(
        record.dueDate!,
      ).isBefore(DateUtils.dateOnly(DateTime.now()));
  final name = displayName(record.personName);
  if (overdue) {
    return 'Hi $name, $amount was due on $date. Could you please send it today? Thank you!';
  }
  if (date != null) {
    return 'Hi $name, a gentle reminder that $amount is due on $date. Please send it when you can. Thank you!';
  }
  return 'Hi $name, a gentle reminder about $amount. Please send it when you can. Thank you!';
}

Future<String?> _savedMoneyPhone(AppDatabase db, String name) async {
  final row =
      await (db.select(db.settings)
            ..where((setting) => setting.key.equals(_moneyPhoneKey(name))))
          .getSingleOrNull();
  return row?.value;
}

Future<String?> _savedMoneyUpi(AppDatabase db, String name) async {
  final row =
      await (db.select(db.settings)
            ..where((setting) => setting.key.equals(_moneyUpiKey(name))))
          .getSingleOrNull();
  return row?.value;
}

String _whatsAppDigits(String phone) {
  final digits = phone.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 10) return '91$digits';
  if (digits.length == 11 && digits.startsWith('0')) {
    return '91${digits.substring(1)}';
  }
  return digits;
}

Future<void> _shareMoneyReminder(
  BuildContext context,
  MoneyRecordDetail detail, {
  int? amountPaise,
}) async {
  final db = ProviderScope.containerOf(context).read(databaseProvider);
  final phone = await _savedMoneyPhone(
    db,
    _moneyPersonSettingName(detail.record.personName, detail.record.personTag),
  );
  if (!context.mounted) return;
  if (phone == null || _whatsAppDigits(phone).length < 11) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 5),
        content: Text(
          'Add a phone number for ${displayName(detail.record.personName)}',
        ),
        action: SnackBarAction(
          label: 'Edit',
          onPressed: () =>
              openFinanceSheet(context, MoneyFormSheet(record: detail.record)),
        ),
      ),
    );
    return;
  }
  final digits = _whatsAppDigits(phone);
  final message = _moneyReminderMessage(detail, amountPaise: amountPaise);
  final uri = Uri.parse(
    'https://wa.me/$digits?text=${Uri.encodeComponent(message)}',
  );
  AppLifecycleListener? listener;
  var leftApp = false;
  listener = AppLifecycleListener(
    onStateChange: (state) {
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        leftApp = true;
      } else if (state == AppLifecycleState.resumed && leftApp) {
        listener?.dispose();
        unawaited(
          db
              .into(db.settings)
              .insertOnConflictUpdate(
                SettingsCompanion.insert(
                  key: _moneyRemindedKey(detail.record.id),
                  value: DateTime.now().toIso8601String(),
                ),
              ),
        );
      }
    },
  );
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } catch (error) {
    debugPrint('WhatsApp reminder launch failed: $error');
  }
  listener.dispose();
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Could not open WhatsApp.'),
          Row(
            children: [
              TextButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: message)),
                child: const Text('Copy message'),
              ),
              TextButton(
                onPressed: () => launchUrl(
                  Uri.parse('sms:$digits?body=${Uri.encodeComponent(message)}'),
                  mode: LaunchMode.externalApplication,
                ),
                child: const Text('Send SMS'),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

Future<void> shareMoneyReminder(
  BuildContext context,
  MoneyRecordDetail detail, {
  int? amountPaise,
}) => _shareMoneyReminder(context, detail, amountPaise: amountPaise);

class _UpiPaymentDialog extends StatefulWidget {
  const _UpiPaymentDialog({
    required this.name,
    required this.remainingPaise,
    required this.savedUpiId,
  });

  final String name;
  final int remainingPaise;
  final String? savedUpiId;

  @override
  State<_UpiPaymentDialog> createState() => _UpiPaymentDialogState();
}

class _UpiPaymentDialogState extends State<_UpiPaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _upiId = TextEditingController(text: widget.savedUpiId);
  late final _amount = TextEditingController(
    text: rupeesText(widget.remainingPaise),
  );

  @override
  void dispose() {
    _upiId.dispose();
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text('Pay ${displayName(widget.name)}'),
    content: Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Choose a UPI app to send money. FinKeep will not mark this record paid automatically.',
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: _moneyMuted(context)),
          ),
          const SizedBox(height: 18),
          TextFormField(
            controller: _upiId,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Payee UPI ID',
              hintText: 'name@bank',
            ),
            validator: _upiIdError,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Amount',
              prefixText: '₹ ',
            ),
            validator: (value) {
              final error = _moneyAmountText(value);
              if (error != null) return error;
              final paise = parseRupeesToPaise(value!);
              if (paise > widget.remainingPaise) {
                return 'Cannot exceed the remaining balance';
              }
              return null;
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton.icon(
        style: FilledButton.styleFrom(
          backgroundColor: _moneyAccent(context),
          foregroundColor: AppTheme.homePaletteOf(context).onBrand,
        ),
        onPressed: () {
          if (!_formKey.currentState!.validate()) return;
          Navigator.pop(context, (
            _upiId.text.trim(),
            parseRupeesToPaise(_amount.text),
          ));
        },
        icon: const Icon(Icons.open_in_new, size: 18),
        label: const Text('Choose UPI app'),
      ),
    ],
  );
}

Future<void> _payBorrowedRecord(
  BuildContext context,
  MoneyRecordDetail detail,
) async {
  if (detail.record.direction != MoneyDirection.borrowed ||
      detail.summary.remainingAmountPaise <= 0) {
    return;
  }
  final db = ProviderScope.containerOf(context).read(databaseProvider);
  final savedId = await _savedMoneyUpi(
    db,
    _moneyPersonSettingName(detail.record.personName, detail.record.personTag),
  );
  if (!context.mounted) return;
  final payment = await showDialog<(String, int)>(
    context: context,
    builder: (_) => _UpiPaymentDialog(
      name: detail.record.personName,
      remainingPaise: detail.summary.remainingAmountPaise,
      savedUpiId: savedId,
    ),
  );
  if (payment == null || !context.mounted) return;
  final (upiId, amountPaise) = payment;
  final uri = buildMoneyUpiUri(
    upiId: upiId,
    payeeName: detail.record.personName,
    amountPaise: amountPaise,
  );
  final isAndroid = Theme.of(context).platform == TargetPlatform.android;
  try {
    bool opened;
    if (isAndroid) {
      try {
        opened =
            await const MethodChannel(
              'finkeep/upi',
            ).invokeMethod<bool>('openChooser', {'uri': uri.toString()}) ??
            false;
      } on MissingPluginException {
        opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } else {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    if (!context.mounted) return;
    if (!opened) throw StateError('No UPI app could open the payment.');
    try {
      await db
          .into(db.settings)
          .insertOnConflictUpdate(
            SettingsCompanion.insert(
              key: _moneyUpiKey(
                _moneyPersonSettingName(
                  detail.record.personName,
                  detail.record.personTag,
                ),
              ),
              value: upiId,
            ),
          );
    } catch (error) {
      debugPrint('Could not save payee UPI ID: $error');
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 8),
        content: const Text(
          'UPI opened. Record repayment only after it succeeds.',
        ),
        action: SnackBarAction(
          label: 'Record',
          onPressed: () {
            if (!context.mounted) return;
            openFinanceSheet(
              context,
              RepaymentSheet(
                recordId: detail.record.id,
                remainingPaise: detail.summary.remainingAmountPaise,
              ),
            );
          },
        ),
      ),
    );
  } catch (error) {
    debugPrint('UPI handoff failed: $error');
    if (!context.mounted) return;
    final message = switch (error) {
      MissingPluginException() =>
        'This install needs updating before it can open UPI apps.',
      PlatformException(code: 'NO_UPI_APP') =>
        'No UPI payment app is available on this phone.',
      PlatformException(code: 'UPI_BLOCKED') =>
        'Android blocked the UPI app. Check its settings and try again.',
      PlatformException(code: 'INVALID_UPI_URI') =>
        'The payment link could not be created. Check the UPI ID.',
      _ =>
        'Could not open a UPI app. Check that one is installed and try again.',
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        persist: false,
        duration: const Duration(seconds: 5),
        content: Text(message),
        action: SnackBarAction(
          label: 'Copy UPI ID',
          onPressed: () => Clipboard.setData(ClipboardData(text: upiId)),
        ),
      ),
    );
  }
}

String? _moneyAmountText(String? value) {
  final error = amountText(value);
  if (error != null) return error;
  final normalized = value!.trim().replaceAll(',', '');
  if (!RegExp(r'^(?:\d+(?:\.\d{1,2})?|\.\d{1,2})$').hasMatch(normalized)) {
    return 'Use at most 2 decimal places';
  }
  return null;
}

String _moneyRelativeDue(DateTime due, DateTime today) {
  return formatDayDistance(due, today);
}

String _moneyDatedDue(DateTime due, DateTime today) =>
    formatDatedDistance(due, today);

class _PersonBalance {
  _PersonBalance(this.name, this.records, {this.tag});

  final String name;
  final String? tag;
  final List<MoneyRecordDetail> records;

  String get displayLabel => tag?.trim().isNotEmpty == true
      ? '${displayName(name)} · ${tag!.trim()}'
      : displayName(name);

  late final int total = records.fold(
    0,
    (sum, item) => sum + item.record.amountPaise,
  );
  late final int remaining = records.fold(
    0,
    (sum, item) => sum + item.summary.remainingAmountPaise,
  );
  late final int repaid = records.fold(
    0,
    (sum, item) => sum + item.summary.repaidAmountPaise,
  );
  DateTime? get settledOn {
    if (remaining > 0) return null;
    final dates =
        records
            .expand((item) => item.repayments)
            .map((payment) => payment.paidOn)
            .toList()
          ..sort();
    return dates.lastOrNull;
  }

  late final DateTime? nearestDue = () {
    final dates =
        records
            .where(
              (item) =>
                  item.summary.remainingAmountPaise > 0 &&
                  item.record.dueDate != null,
            )
            .map((item) => item.record.dueDate!)
            .toList()
          ..sort();
    return dates.firstOrNull;
  }();

  late final bool overdue =
      remaining > 0 &&
      nearestDue != null &&
      DateTime(nearestDue!.year, nearestDue!.month, nearestDue!.day).isBefore(
        DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day),
      );

  String get statusLabel {
    if (remaining == 0) return 'Settled';
    if (overdue) return 'Overdue';
    if (repaid > 0) return 'Partially paid';
    if (nearestDue != null) {
      final relative = _moneyRelativeDue(nearestDue!, DateTime.now());
      return relative.startsWith('in ') ? 'Due $relative' : relative;
    }
    return 'Unpaid';
  }
}

List<_PersonBalance> _groupMoneyRecords(List<MoneyRecordDetail> records) {
  final grouped = <String, List<MoneyRecordDetail>>{};
  for (final item in records) {
    grouped
        .putIfAbsent(
          _moneyPersonKey(item.record.personName, item.record.personTag),
          () => [],
        )
        .add(item);
  }
  final people = [
    for (final group in grouped.values)
      _PersonBalance(
        group.first.record.personName.trim(),
        group,
        tag: group.first.record.personTag,
      ),
  ];
  people.sort((a, b) {
    if (a.overdue != b.overdue) return a.overdue ? -1 : 1;
    if ((a.remaining == 0) != (b.remaining == 0)) {
      return a.remaining == 0 ? 1 : -1;
    }
    final aDue = a.nearestDue;
    final bDue = b.nearestDue;
    if (aDue == null && bDue != null) return 1;
    if (aDue != null && bDue == null) return -1;
    if (aDue != null && bDue != null) {
      final order = aDue.compareTo(bDue);
      if (order != 0) return order;
    }
    return a.displayLabel.toLowerCase().compareTo(b.displayLabel.toLowerCase());
  });
  return people;
}

const _moneyPersonColors = AppTheme.avatarColors;

Color _moneyInk(BuildContext context) => AppTheme.colorsOf(context).text;
Color _moneyMuted(BuildContext context) =>
    AppTheme.colorsOf(context).secondaryText;
Color _moneyBorder(BuildContext context) => AppTheme.colorsOf(context).outline;
Color _moneyAccent(BuildContext context) => AppTheme.emiIdentityInkOf(context);

Color _moneyPrimaryCardSurface(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? AppTheme.homePaletteOf(context).surface
    : const Color(0xFFFAFBFD);

BoxDecoration _moneySurface(BuildContext context, {double radius = 22}) {
  final colors = AppTheme.homePaletteOf(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  return BoxDecoration(
    color: _moneyPrimaryCardSurface(context),
    borderRadius: BorderRadius.circular(radius),
    border: dark ? Border.all(color: colors.line) : null,
    boxShadow: dark
        ? null
        : [
            BoxShadow(
              color: colors.text.withValues(alpha: .055),
              blurRadius: 20,
              offset: const Offset(0, 7),
            ),
          ],
  );
}

class _MoneyProgressTicks extends StatelessWidget {
  const _MoneyProgressTicks({
    required this.progress,
    required this.color,
    required this.verb,
  });

  final double progress;
  final Color color;
  final String verb;

  @override
  Widget build(BuildContext context) {
    final completed = (progress.clamp(0, 1) * 5).round();
    return Semantics(
      label: '${(progress.clamp(0, 1) * 100).round()} percent $verb',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var index = 0; index < 5; index++)
            Padding(
              padding: EdgeInsets.only(right: index == 4 ? 0 : 3),
              child: Container(
                width: 11,
                height: 5,
                decoration: BoxDecoration(
                  color: index < completed
                      ? color
                      : AppTheme.homePaletteOf(context).line,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

DueListGroup _moneyDueGroup(DateTime? due, DateTime today) {
  if (due == null) return DueListGroup.nextMonthAndBeyond;
  final dueDay = DateTime(due.year, due.month, due.day);
  if (dueDay.isBefore(today)) return DueListGroup.overdue;
  if (dueDay.difference(today).inDays <= 7) return DueListGroup.thisWeek;
  if (dueDay.year == today.year && dueDay.month == today.month) {
    return DueListGroup.laterThisMonth;
  }
  return DueListGroup.nextMonthAndBeyond;
}

typedef _MoneyVisualKey = ({MoneyDirection direction, DateTime today});
final _moneyVisualProvider =
    Provider.family<_MoneyVisualData?, _MoneyVisualKey>((ref, key) {
      final records = ref.watch(moneyRecordsProvider).valueOrNull;
      if (records == null) return null;
      return _MoneyVisualData(
        records
            .where((item) => item.record.direction == key.direction)
            .toList(),
        key.today,
      );
    });

final _moneyRemindedProvider = StreamProvider<Map<int, DateTime>>((ref) {
  final db = ref.watch(databaseProvider);
  return (db.select(db.settings)
        ..where((setting) => setting.key.like('money.reminded.%')))
      .watch()
      .map((rows) {
        final result = <int, DateTime>{};
        for (final row in rows) {
          final id = int.tryParse(row.key.substring('money.reminded.'.length));
          final date = DateTime.tryParse(row.value);
          if (id != null && date != null) result[id] = date;
        }
        return result;
      });
});

class _MoneyVisualData {
  _MoneyVisualData(List<MoneyRecordDetail> records, DateTime now)
    : people = _groupMoneyRecords(records),
      today = DateTime(now.year, now.month, now.day),
      months = List.generate(6, (index) {
        final month = DateTime(now.year, now.month + index);
        final due = records
            .where(
              (item) =>
                  item.summary.remainingAmountPaise > 0 &&
                  item.record.dueDate?.year == month.year &&
                  item.record.dueDate?.month == month.month,
            )
            .toList();
        return (month, due);
      });

  final List<_PersonBalance> people;
  final DateTime today;
  final List<(DateTime, List<MoneyRecordDetail>)> months;
  late final int originalTotal = people.fold(
    0,
    (sum, person) => sum + person.total,
  );
  late final int repaid = people.fold(0, (sum, person) => sum + person.repaid);
  late final int outstanding = originalTotal - repaid;
  late final List<_PersonBalance> overduePeople = people
      .where((person) => person.overdue)
      .toList();
  late final int overdueTotal = overduePeople.fold<int>(
    0,
    (sum, person) => sum + person.remaining,
  );
  late final Map<String, Color> personColors = () {
    final ordered = people.toList()
      ..sort(
        (a, b) =>
            a.records.first.record.id.compareTo(b.records.first.record.id),
      );
    return {
      for (var index = 0; index < ordered.length; index++)
        ordered[index].name.toLowerCase(): switch (ordered[index].name
            .toLowerCase()) {
          'sandeep' => AppTheme.avatarColors[0],
          'laxman' => AppTheme.avatarColors[1],
          'jeevan' => AppTheme.avatarColors[2],
          _ => _moneyPersonColors[index % _moneyPersonColors.length],
        },
    };
  }();
  late final List<int> monthTotals = [
    for (final month in months)
      month.$2.fold<int>(
        0,
        (sum, item) => sum + item.summary.remainingAmountPaise,
      ),
  ];
  late final List<_PersonBalance> active = people
      .where((person) => person.remaining > 0)
      .toList();
  late final List<RingSegment> ringSegments = active.isEmpty
      ? [
          const RingSegment(
            label: 'All settled',
            paid: 1,
            total: 1,
            color: AppTheme.receive,
          ),
        ]
      : [
          for (var index = 0; index < active.length && index < 6; index++)
            RingSegment(
              label: active[index].name,
              paid: active[index].remaining,
              total: active[index].remaining,
              color: _moneyPersonColors[index],
            ),
          if (active.length > 6)
            RingSegment(
              label: 'Others',
              paid: active
                  .skip(6)
                  .fold<int>(0, (sum, person) => sum + person.remaining),
              total: active
                  .skip(6)
                  .fold<int>(0, (sum, person) => sum + person.remaining),
              color: AppTheme.mutedText,
            ),
        ];
  late final _PersonBalance? biggest = () {
    final ranked = active.toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    return ranked.firstOrNull;
  }();

  late final List<MoneyRecordDetail> dueSoonRecords = [
    for (final person in active)
      for (final item in person.records)
        if (item.summary.remainingAmountPaise > 0 &&
            item.record.dueDate != null &&
            DateTime(
                  item.record.dueDate!.year,
                  item.record.dueDate!.month,
                  item.record.dueDate!.day,
                ).difference(today).inDays >=
                0 &&
            DateTime(
                  item.record.dueDate!.year,
                  item.record.dueDate!.month,
                  item.record.dueDate!.day,
                ).difference(today).inDays <=
                7)
          item,
  ];
  late final List<_PersonBalance> dueSoonPeople = active
      .where(
        (person) => dueSoonRecords.any(
          (item) => person.records.any(
            (record) => record.record.id == item.record.id,
          ),
        ),
      )
      .toList();
  late final MoneyRecordDetail? nextDatedRecord = () {
    final sorted =
        active
            .expand((person) => person.records)
            .where(
              (item) =>
                  item.summary.remainingAmountPaise > 0 &&
                  item.record.dueDate != null &&
                  !DateUtils.dateOnly(item.record.dueDate!).isBefore(today),
            )
            .toList()
          ..sort((a, b) => a.record.dueDate!.compareTo(b.record.dueDate!));
    return sorted.firstOrNull;
  }();
}

class _MoneyScreenState extends ConsumerState<MoneyScreen> {
  MoneyDirection _direction = MoneyDirection.given;
  final _filters = <MoneyDirection, _MoneyFilter>{
    MoneyDirection.given: _MoneyFilter.all,
    MoneyDirection.borrowed: _MoneyFilter.all,
  };
  final _searches = <MoneyDirection, TextEditingController>{
    MoneyDirection.given: TextEditingController(),
    MoneyDirection.borrowed: TextEditingController(),
  };
  final _chipScrolls = <MoneyDirection, ScrollController>{
    MoneyDirection.given: ScrollController(),
    MoneyDirection.borrowed: ScrollController(),
  };
  final _queries = <MoneyDirection, String>{
    MoneyDirection.given: '',
    MoneyDirection.borrowed: '',
  };
  Timer? _searchDebounce;
  bool _showScrolledTotal = false;
  final _scrolledPastTotal = <MoneyDirection, bool>{};
  final _remindersInFlight = <int>{};
  final _pageController = PageController();
  _MoneyVisualData _visualFor(
    List<MoneyRecordDetail> items,
    MoneyDirection direction,
  ) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return ref.watch(
          _moneyVisualProvider((direction: direction, today: today)),
        ) ??
        _MoneyVisualData(
          items.where((item) => item.record.direction == direction).toList(),
          now,
        );
  }

  void _selectDirection(MoneyDirection direction) {
    _pageController.animateToPage(
      direction == MoneyDirection.given ? 0 : 1,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _remindPerson(_PersonBalance person) async {
    final open =
        person.records
            .where((item) => item.summary.remainingAmountPaise > 0)
            .toList()
          ..sort((a, b) {
            final aDue = a.record.dueDate;
            final bDue = b.record.dueDate;
            if (aDue == null) return bDue == null ? 0 : 1;
            if (bDue == null) return -1;
            return aDue.compareTo(bDue);
          });
    if (open.isNotEmpty) await _remindRecord(open.first);
  }

  Future<void> _remindRecord(MoneyRecordDetail detail) async {
    if (!_remindersInFlight.add(detail.record.id)) return;
    try {
      await _shareMoneyReminder(context, detail);
    } catch (error, stackTrace) {
      debugPrint('Could not open Money reminder: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open the reminder. Please try again.'),
          ),
        );
      }
    } finally {
      _remindersInFlight.remove(detail.record.id);
    }
  }

  Future<void> _payPerson(_PersonBalance person) async {
    final open = person.records
        .where((item) => item.summary.remainingAmountPaise > 0)
        .toList();
    if (open.isEmpty) return;
    final detail = await _pickPersonRecord(open);
    if (mounted && detail != null) await _payBorrowedRecord(context, detail);
  }

  Future<MoneyRecordDetail?> _pickPersonRecord(
    List<MoneyRecordDetail> records,
  ) async {
    if (records.length == 1) return records.first;
    return showModalBottomSheet<MoneyRecordDetail>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Choose a record')),
            for (final detail in records)
              ListTile(
                title: Text(displayName(detail.record.personName)),
                subtitle: Text(
                  'Recorded ${formatDate(detail.record.recordDate)} · ${detail.summary.remainingAmountPaise == 0 ? 'Settled' : 'Open'}${detail.record.notes?.trim().isNotEmpty == true ? '\n${detail.record.notes!.trim()}' : ''}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: AmountText(detail.summary.remainingAmountPaise),
                onTap: () => Navigator.pop(sheetContext, detail),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showPersonActions(_PersonBalance person) async {
    final open = person.records
        .where((detail) => detail.summary.remainingAmountPaise > 0)
        .toList();
    final action = await showModalBottomSheet<_MoneyRowAction>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(person.displayLabel)),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit'),
              onTap: () => Navigator.pop(sheetContext, _MoneyRowAction.edit),
            ),
            if (open.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.payments_outlined),
                title: const Text('Record payment'),
                onTap: () =>
                    Navigator.pop(sheetContext, _MoneyRowAction.repayment),
              ),
            if (open.isNotEmpty && _direction == MoneyDirection.borrowed)
              ListTile(
                leading: const Icon(Icons.account_balance_wallet_outlined),
                title: const Text('Pay with UPI'),
                onTap: () => Navigator.pop(sheetContext, _MoneyRowAction.pay),
              ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Add record'),
              onTap: () => Navigator.pop(sheetContext, _MoneyRowAction.add),
            ),
            ListTile(
              leading: const Icon(Icons.history),
              title: const Text('History'),
              onTap: () => Navigator.pop(sheetContext, _MoneyRowAction.history),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete'),
              onTap: () => Navigator.pop(sheetContext, _MoneyRowAction.delete),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == _MoneyRowAction.add) {
      openFinanceSheet(
        context,
        MoneyFormSheet(
          initialDirection: _direction,
          initialPerson: person.name,
          initialPersonTag: person.tag,
        ),
      );
      return;
    }
    if (action == _MoneyRowAction.history) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              MoneyPersonScreen(person.name, _direction, personTag: person.tag),
        ),
      );
      return;
    }
    final detail = await _pickPersonRecord(
      action == _MoneyRowAction.repayment || action == _MoneyRowAction.pay
          ? open
          : person.records,
    );
    if (!mounted || detail == null) return;
    switch (action) {
      case _MoneyRowAction.edit:
        openFinanceSheet(context, MoneyFormSheet(record: detail.record));
      case _MoneyRowAction.repayment:
        openFinanceSheet(
          context,
          RepaymentSheet(
            recordId: detail.record.id,
            remainingPaise: detail.summary.remainingAmountPaise,
          ),
        );
      case _MoneyRowAction.pay:
        await _payBorrowedRecord(context, detail);
      case _MoneyRowAction.delete:
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Delete record?'),
            content: const Text('The record will move to the Recycle bin.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        );
        if (confirmed == true && mounted) {
          await ref
              .read(financeRepositoryProvider)
              .deleteMoneyRecord(detail.record.id);
        }
      case _MoneyRowAction.add:
      case _MoneyRowAction.history:
        break;
    }
  }

  void _openInsight(_MoneyInsight insight, _MoneyVisualData visual) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (context) => _MoneyInsightSheet(
        insight: insight,
        visual: visual,
        direction: _direction,
      ),
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _pageController.dispose();
    for (final controller in _searches.values) {
      controller.dispose();
    }
    for (final controller in _chipScrolls.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _buildPage(
    BuildContext context,
    List<MoneyRecordDetail> items,
    MoneyDirection direction,
  ) {
    final visual = _visualFor(items, direction);
    final reminded =
        ref.watch(_moneyRemindedProvider).valueOrNull ??
        const <int, DateTime>{};
    final people = visual.people;
    final filter = _filters[direction]!;
    final query = _queries[direction]!;
    final visible = people.where((person) {
      final matches = switch (filter) {
        _MoneyFilter.all => true,
        _MoneyFilter.unpaid => person.remaining > 0 && person.repaid == 0,
        _MoneyFilter.partial => person.remaining > 0 && person.repaid > 0,
        _MoneyFilter.overdue => person.overdue,
        _MoneyFilter.settled => person.remaining == 0,
      };
      return matches &&
          (query.isEmpty || person.displayLabel.toLowerCase().contains(query));
    }).toList();
    final grouped = <DueListGroup, List<_PersonBalance>>{};
    final settled = <_PersonBalance>[];
    for (final person in visible) {
      if (person.remaining == 0) {
        settled.add(person);
      } else {
        grouped
            .putIfAbsent(
              _moneyDueGroup(person.nearestDue, visual.today),
              () => [],
            )
            .add(person);
      }
    }
    final rows = <(String?, _PersonBalance?, int)>[];
    for (final group in DueListGroup.values) {
      final members = grouped[group];
      if (members == null || members.isEmpty) continue;
      final total = members.fold<int>(
        0,
        (sum, person) => sum + person.remaining,
      );
      rows.add((
        switch (group) {
          DueListGroup.overdue => 'Overdue',
          DueListGroup.thisWeek => 'Within 7 days',
          DueListGroup.laterThisMonth => 'This month',
          DueListGroup.nextMonthAndBeyond || DueListGroup.noDueDate => 'Later',
        },
        null,
        total,
      ));
      for (final person in members) {
        rows.add((null, person, 0));
      }
    }
    if (settled.isNotEmpty && filter == _MoneyFilter.settled) {
      rows.add((
        'Settled',
        null,
        settled.fold<int>(0, (sum, person) => sum + person.repaid),
      ));
      for (final person in settled) {
        rows.add((null, person, 0));
      }
    }
    return ScrollConfiguration(
      behavior: const _MoneyClampedScrollBehavior(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (direction != _direction) return false;
          final past = notification.metrics.pixels > 80;
          _scrolledPastTotal[direction] = past;
          if (past != _showScrolledTotal) {
            setState(() => _showScrolledTotal = past);
          }
          return false;
        },
        child: Stack(
          children: [
            CustomScrollView(
              key: PageStorageKey('money-${direction.name}'),
              physics: const ClampingScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.only(top: 8),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _MoneyHero(
                          visual: visual,
                          direction: direction,
                          onInsight: (insight) => _openInsight(insight, visual),
                        ),
                        if (people.length >= 6)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                            child: TextField(
                              controller: _searches[direction],
                              onChanged: (value) {
                                _searchDebounce?.cancel();
                                _searchDebounce = Timer(
                                  const Duration(milliseconds: 180),
                                  () {
                                    if (mounted) {
                                      setState(
                                        () => _queries[direction] = value
                                            .trim()
                                            .toLowerCase(),
                                      );
                                    }
                                  },
                                );
                              },
                              decoration: financeFieldDecoration(
                                context,
                                hint: 'Search people',
                                icon: Icons.search,
                              ),
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  direction == MoneyDirection.given
                                      ? 'People who owe you'
                                      : 'People you owe',
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ),
                              Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text:
                                          '${people.where((person) => person.remaining > 0).length}',
                                      style: TextStyle(
                                        color: AppTheme.homePaletteOf(
                                          context,
                                        ).text,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    const TextSpan(text: ' open'),
                                  ],
                                ),
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: _moneyMuted(context),
                                      fontSize: 13,
                                    ),
                              ),
                            ],
                          ),
                        ),
                        SingleChildScrollView(
                          controller: _chipScrolls[direction],
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              for (final entry in const [
                                (_MoneyFilter.all, 'All'),
                                (_MoneyFilter.unpaid, 'Unpaid'),
                                (_MoneyFilter.partial, 'Partly paid'),
                                (_MoneyFilter.overdue, 'Overdue'),
                                (_MoneyFilter.settled, 'Settled'),
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(entry.$2),
                                    selected: filter == entry.$1,
                                    showCheckmark: false,
                                    onSelected: (_) => setState(
                                      () => _filters[direction] = entry.$1,
                                    ),
                                    backgroundColor: AppTheme.homePaletteOf(
                                      context,
                                    ).surface,
                                    selectedColor: _moneyInk(context),
                                    labelStyle: Theme.of(context)
                                        .textTheme
                                        .bodySmall
                                        ?.copyWith(
                                          color: filter == entry.$1
                                              ? AppTheme.homePaletteOf(
                                                  context,
                                                ).bg
                                              : _moneyMuted(context),
                                          fontWeight: filter == entry.$1
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                        ),
                                    side: BorderSide(
                                      color: filter == entry.$1
                                          ? _moneyInk(context)
                                          : _moneyBorder(context),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(18),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 7,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (rows.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        16,
                        16,
                        NotchedNavigationMetrics.contentPadding(context),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 56,
                              height: 56,
                              decoration: BoxDecoration(
                                color: AppTheme.homePaletteOf(
                                  context,
                                ).surfaceAlt,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                people.isEmpty
                                    ? Icons.account_balance_wallet_outlined
                                    : switch (filter) {
                                        _MoneyFilter.settled =>
                                          Icons.check_circle_outline,
                                        _MoneyFilter.overdue =>
                                          Icons.event_available_outlined,
                                        _MoneyFilter.partial =>
                                          Icons.pie_chart_outline,
                                        _MoneyFilter.unpaid =>
                                          Icons.done_all_outlined,
                                        _MoneyFilter.all =>
                                          Icons.inbox_outlined,
                                      },
                                size: 28,
                                color: _moneyInk(context),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              people.isEmpty
                                  ? 'No records yet. Tap + to add money you ${direction == MoneyDirection.given ? 'gave' : 'borrowed'}.'
                                  : filter == _MoneyFilter.all &&
                                        settled.isNotEmpty
                                  ? 'All balances are settled.'
                                  : switch (filter) {
                                      _MoneyFilter.unpaid =>
                                        'No unpaid records',
                                      _MoneyFilter.partial =>
                                        'No partly paid records',
                                      _MoneyFilter.overdue =>
                                        'No overdue records',
                                      _MoneyFilter.settled =>
                                        'No settled records',
                                      _MoneyFilter.all =>
                                        'No records available',
                                    },
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    color: _moneyInk(context),
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                            if (people.isEmpty)
                              TextButton(
                                onPressed: () => openFinanceSheet(
                                  context,
                                  MoneyFormSheet(initialDirection: direction),
                                ),
                                child: const Text('Add record'),
                              ),
                            if (filter == _MoneyFilter.all &&
                                settled.isNotEmpty)
                              TextButton(
                                onPressed: () => setState(
                                  () => _filters[direction] =
                                      _MoneyFilter.settled,
                                ),
                                child: const Text('View settled'),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final person = row.$2;
                      if (person == null) {
                        final isSettled = row.$1!.startsWith('Settled');
                        final count = isSettled
                            ? settled.length
                            : rows
                                  .skip(index + 1)
                                  .takeWhile((item) => item.$2 != null)
                                  .length;
                        return InkWell(
                          onTap: isSettled && filter != _MoneyFilter.settled
                              ? () => setState(
                                  () => _filters[direction] =
                                      _MoneyFilter.settled,
                                )
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 22, 16, 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    row.$1!,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: row.$1 == 'Overdue'
                                              ? AppTheme.homePaletteOf(
                                                  context,
                                                ).out.text
                                              : _moneyInk(context),
                                        ),
                                  ),
                                ),
                                if (!isSettled ||
                                    filter == _MoneyFilter.settled)
                                  Text(
                                    '$count ${count == 1 ? 'person' : 'people'} · ',
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: _moneyMuted(context)),
                                  ),
                                AmountText(
                                  row.$3,
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(
                                        color: _moneyInk(context),
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      return Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: _MoneyPersonTile(
                          key: ValueKey(
                            '${direction.name}:${_moneyPersonKey(person.name, person.tag)}',
                          ),
                          person: person,
                          direction: direction,
                          lastReminded: person.records
                              .map((item) => reminded[item.record.id])
                              .whereType<DateTime>()
                              .fold<DateTime?>(
                                null,
                                (latest, date) =>
                                    latest == null || date.isAfter(latest)
                                    ? date
                                    : latest,
                              ),
                          onRemind:
                              direction == MoneyDirection.given &&
                                  person.remaining > 0
                              ? () => _remindPerson(person)
                              : null,
                          onPay:
                              direction == MoneyDirection.borrowed &&
                                  person.remaining > 0
                              ? () => _payPerson(person)
                              : null,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => MoneyPersonScreen(
                                person.name,
                                direction,
                                personTag: person.tag,
                              ),
                            ),
                          ),
                          onLongPress: () => _showPersonActions(person),
                        ),
                      );
                    },
                  ),
                if (rows.isNotEmpty)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: NotchedNavigationMetrics.contentPadding(context),
                    ),
                  ),
              ],
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 12,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Theme.of(context).colorScheme.surface,
                        Theme.of(
                          context,
                        ).colorScheme.surface.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AsyncView(
        value: ref.watch(moneyRecordsProvider),
        builder: (items) {
          return Column(
            children: [
              ColoredBox(
                color: Theme.of(context).colorScheme.surface,
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      SizedBox(
                        height: 56,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Money',
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(
                                        color: _moneyInk(context),
                                        fontSize: 26,
                                        fontWeight: FontWeight.w800,
                                      ),
                                ),
                              ),
                              const SectionReminderButton(
                                type: FinanceReminderType.money,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: SizedBox(
                          height: 48,
                          child: Stack(
                            children: [
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: ColoredBox(
                                  color: _moneyBorder(context),
                                  child: const SizedBox(height: 1),
                                ),
                              ),
                              Row(
                                children: [
                                  for (final (direction, label) in const [
                                    (MoneyDirection.given, 'Money given'),
                                    (MoneyDirection.borrowed, 'Money borrowed'),
                                  ])
                                    Expanded(
                                      child: Semantics(
                                        selected: _direction == direction,
                                        button: true,
                                        child: InkWell(
                                          onTap: () =>
                                              _selectDirection(direction),
                                          child: Center(
                                            child: IntrinsicWidth(
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.end,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.stretch,
                                                children: [
                                                  Text(
                                                    label,
                                                    textAlign: TextAlign.center,
                                                    maxLines: 1,
                                                    softWrap: false,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodyMedium
                                                        ?.copyWith(
                                                          fontSize: 14,
                                                          color:
                                                              _direction ==
                                                                  direction
                                                              ? _moneyInk(
                                                                  context,
                                                                )
                                                              : _moneyMuted(
                                                                  context,
                                                                ),
                                                          fontWeight:
                                                              _direction ==
                                                                  direction
                                                              ? FontWeight.w700
                                                              : FontWeight.w500,
                                                        ),
                                                  ),
                                                  const SizedBox(height: 10),
                                                  AnimatedContainer(
                                                    duration: const Duration(
                                                      milliseconds: 180,
                                                    ),
                                                    height: 3,
                                                    decoration: BoxDecoration(
                                                      color:
                                                          _direction ==
                                                              direction
                                                          ? _moneyInk(context)
                                                          : Colors.transparent,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            2,
                                                          ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      Container(
                        height: 1,
                        color: _showScrolledTotal
                            ? _moneyBorder(context)
                            : Theme.of(context).colorScheme.surface,
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pageController,
                  onPageChanged: (page) {
                    final next = page == 0
                        ? MoneyDirection.given
                        : MoneyDirection.borrowed;
                    for (final chips in _chipScrolls.values) {
                      if (chips.hasClients) chips.jumpTo(0);
                    }
                    setState(() {
                      _direction = next;
                      _showScrolledTotal = _scrolledPastTotal[next] ?? false;
                    });
                  },
                  children: [
                    _buildPage(context, items, MoneyDirection.given),
                    _buildPage(context, items, MoneyDirection.borrowed),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SummaryValue extends StatelessWidget {
  const _SummaryValue({
    required this.label,
    required this.value,
    this.emphasized = false,
  });

  final String label;
  final int value;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final color = emphasized ? _moneyAccent(context) : _moneyInk(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: _moneyMuted(context),
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: AmountText(
            value,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: color,
              fontSize: 16,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

enum _MoneyInsight { due, recovered, biggest }

class _MoneyHero extends StatelessWidget {
  const _MoneyHero({
    required this.visual,
    required this.direction,
    required this.onInsight,
  });

  final _MoneyVisualData visual;
  final MoneyDirection direction;
  final ValueChanged<_MoneyInsight> onInsight;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    final given = direction == MoneyDirection.given;
    final percent = visual.originalTotal == 0
        ? 0
        : (visual.repaid * 100 / visual.originalTotal).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
        decoration: BoxDecoration(
          color: colors.surfaceAlt,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            given
                                ? Icons.south_west_rounded
                                : Icons.north_east_rounded,
                            size: 17,
                            color: given
                                ? colors.incoming.text
                                : colors.out.text,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                given ? 'To receive' : 'To repay',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: colors.text2,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: AmountText(
                          visual.outstanding,
                          style: Theme.of(context).textTheme.displaySmall
                              ?.copyWith(
                                color: given
                                    ? colors.incoming.text
                                    : colors.out.text,
                                fontSize: 34,
                                fontWeight: FontWeight.w800,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '$percent%',
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(
                            color: given
                                ? colors.incoming.text
                                : colors.out.text,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                    ),
                    Text(
                      given ? 'recovered' : 'repaid',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: colors.text2,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 7),
                    _MoneyProgressTicks(
                      progress: visual.originalTotal == 0
                          ? 0
                          : visual.repaid / visual.originalTotal,
                      verb: given ? 'received' : 'repaid',
                      color: given
                          ? colors.incoming.graphic
                          : colors.out.graphic,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _MoneyHeroFigure(
                  label: 'Overdue',
                  amount: visual.overdueTotal,
                  valueColor: visual.overdueTotal > 0 ? colors.out.text : null,
                  onTap: () => onInsight(_MoneyInsight.due),
                ),
                Container(width: 1, height: 32, color: colors.line),
                _MoneyHeroFigure(
                  label: 'Due this week',
                  amount: visual.dueSoonRecords.fold<int>(
                    0,
                    (sum, item) => sum + item.summary.remainingAmountPaise,
                  ),
                  onTap: () => onInsight(_MoneyInsight.due),
                ),
                Container(width: 1, height: 32, color: colors.line),
                _MoneyHeroFigure(
                  label: given ? 'Recovered' : 'Repaid',
                  amount: visual.repaid,
                  valueColor: visual.repaid > 0 ? colors.incoming.text : null,
                  onTap: () => onInsight(_MoneyInsight.recovered),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MoneyHeroFigure extends StatelessWidget {
  const _MoneyHeroFigure({
    required this.label,
    required this.amount,
    required this.onTap,
    this.valueColor,
  });
  final String label;
  final int amount;
  final VoidCallback onTap;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) => Expanded(
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                maxLines: 2,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: AppTheme.homePaletteOf(context).text2,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: AmountText(
                  amount,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: valueColor ?? _moneyInk(context),
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _MoneyClampedScrollBehavior extends MaterialScrollBehavior {
  const _MoneyClampedScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => child;
}

class _MoneyInsightSheet extends StatefulWidget {
  const _MoneyInsightSheet({
    required this.insight,
    required this.visual,
    required this.direction,
  });
  final _MoneyInsight insight;
  final _MoneyVisualData visual;
  final MoneyDirection direction;

  @override
  State<_MoneyInsightSheet> createState() => _MoneyInsightSheetState();
}

class _MoneyInsightSheetState extends State<_MoneyInsightSheet> {
  int _selectedMonth = 0;

  @override
  Widget build(BuildContext context) {
    final title = switch (widget.insight) {
      _MoneyInsight.due =>
        widget.direction == MoneyDirection.given ? 'Due soon' : 'Pay soon',
      _MoneyInsight.recovered =>
        widget.direction == MoneyDirection.given ? 'Recovered' : 'Repaid',
      _MoneyInsight.biggest => 'Biggest balance',
    };
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                  tooltip: 'Close',
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (widget.insight == _MoneyInsight.due)
              _dueContent(context)
            else if (widget.insight == _MoneyInsight.recovered)
              _recoveredContent(context)
            else
              _biggestContent(context),
          ],
        ),
      ),
    );
  }

  Widget _dueContent(BuildContext context) {
    final months = widget.visual.months;
    final amounts = widget.visual.monthTotals;
    final maxAmount = amounts.fold<int>(
      0,
      (max, value) => value > max ? value : max,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.visual.active.any((person) => person.overdue)) ...[
          Text(
            'Overdue',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: AppTheme.homePaletteOf(context).out.text,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          for (final person in widget.visual.active.where(
            (person) => person.overdue,
          ))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      person.displayLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  AmountText(person.remaining),
                ],
              ),
            ),
          const SizedBox(height: 18),
        ],
        Text('Next 6 months', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 12),
        SizedBox(
          height: 166,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var index = 0; index < months.length; index++)
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _selectedMonth = index),
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: index == _selectedMonth
                            ? AppTheme.homePaletteOf(context).surfaceAlt
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: AmountText(
                              amounts[index],
                              compact: true,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    fontSize: 12,
                                    color: _moneyMuted(context),
                                  ),
                            ),
                          ),
                          const SizedBox(height: 5),
                          Container(
                            width: 18,
                            height: maxAmount == 0
                                ? 6
                                : 6 + 80 * amounts[index] / maxAmount,
                            decoration: BoxDecoration(
                              color: index == _selectedMonth
                                  ? _moneyAccent(context)
                                  : _moneyAccent(
                                      context,
                                    ).withValues(alpha: .45),
                              borderRadius: BorderRadius.circular(9),
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            DateFormat('MMM').format(months[index].$1),
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  fontSize: 12,
                                  fontWeight: _selectedMonth == index
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Text(
          DateFormat('MMMM yyyy').format(months[_selectedMonth].$1),
          style: Theme.of(
            context,
          ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        if (months[_selectedMonth].$2.isEmpty)
          const Text('No dated balances this month')
        else
          for (final item in months[_selectedMonth].$2)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(child: Text(displayName(item.record.personName))),
                  AmountText(item.summary.remainingAmountPaise),
                ],
              ),
            ),
      ],
    );
  }

  Widget _recoveredContent(BuildContext context) {
    final visual = widget.visual;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SummaryValue(
          label: widget.direction == MoneyDirection.given
              ? 'Given'
              : 'Borrowed',
          value: visual.originalTotal,
        ),
        const SizedBox(height: 8),
        _SummaryValue(
          label: widget.direction == MoneyDirection.given
              ? 'Received'
              : 'Repaid',
          value: visual.repaid,
          emphasized: true,
        ),
        const SizedBox(height: 18),
        for (final person in visual.people)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    person.displayLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  '${person.total == 0 ? 0 : (person.repaid * 100 / person.total).round()}%',
                ),
                const SizedBox(width: 8),
                AmountText(person.repaid),
              ],
            ),
          ),
      ],
    );
  }

  Widget _biggestContent(BuildContext context) {
    final people = widget.visual.active.toList()
      ..sort((a, b) => b.remaining.compareTo(a.remaining));
    final maxAmount = people.isEmpty ? 1 : people.first.remaining;
    if (people.isEmpty) return const Text('All balances are settled');
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final person in people)
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(person.displayLabel)),
                      AmountText(person.remaining),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 7,
                    width: constraints.maxWidth * person.remaining / maxAmount,
                    decoration: BoxDecoration(
                      color:
                          _moneyPersonColors[people.indexOf(person) %
                              _moneyPersonColors.length],
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _MoneyRemindButton extends StatelessWidget {
  const _MoneyRemindButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final accent = _moneyAccent(context);
    final colors = AppTheme.homePaletteOf(context);
    return Semantics(
      label: 'Remind on WhatsApp',
      button: true,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(Icons.send_outlined, size: 17, color: accent),
        label: const Text('Remind'),
        style: OutlinedButton.styleFrom(
          foregroundColor: accent,
          backgroundColor: colors.surfaceAlt,
          side: BorderSide(color: colors.line),
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class _MoneyPayButton extends StatelessWidget {
  const _MoneyPayButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    return Semantics(
      label: 'Pay with UPI',
      button: true,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(Icons.north_east, size: 17, color: colors.out.text),
        label: const Text('Pay'),
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.out.text,
          backgroundColor: colors.surfaceAlt,
          side: BorderSide(color: colors.line),
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class _MoneyPersonTile extends StatefulWidget {
  const _MoneyPersonTile({
    super.key,
    required this.person,
    required this.direction,
    required this.lastReminded,
    required this.onRemind,
    required this.onPay,
    required this.onTap,
    required this.onLongPress,
  });

  final _PersonBalance person;
  final MoneyDirection direction;
  final DateTime? lastReminded;
  final VoidCallback? onRemind;
  final VoidCallback? onPay;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<_MoneyPersonTile> createState() => _MoneyPersonTileState();
}

class _MoneyPersonTileState extends State<_MoneyPersonTile> {
  @override
  Widget build(BuildContext context) {
    final person = widget.person;
    final name = displayName(person.name);
    final due = person.nearestDue;
    final palette = AppTheme.homePaletteOf(context);
    final statusColor = person.remaining == 0
        ? palette.incoming.text
        : person.overdue
        ? palette.out.text
        : person.repaid > 0
        ? palette.brand
        : palette.text2;
    final status = person.remaining == 0
        ? 'Settled'
        : person.overdue
        ? 'Overdue'
        : person.repaid > 0
        ? 'Partly paid'
        : 'Unpaid';
    final days = due == null
        ? null
        : DateTime(due.year, due.month, due.day)
              .difference(
                DateTime(
                  DateTime.now().year,
                  DateTime.now().month,
                  DateTime.now().day,
                ),
              )
              .inDays;
    final dueColor = days != null && days < 0
        ? palette.out.text
        : days != null && days <= 7
        ? palette.bg
        : palette.brand;
    final secondary = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(fontSize: 13, color: _moneyMuted(context));
    return Column(
      children: [
        Material(
          color: Colors.transparent,
          child: InkWell(
            onLongPress: widget.onLongPress,
            onTap: widget.onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 0, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: palette.line),
                      ),
                      child: person.remaining == 0
                          ? Icon(
                              Icons.check,
                              size: 21,
                              color: palette.incoming.text,
                            )
                          : Text(
                              name.isEmpty ? '?' : name[0].toUpperCase(),
                              style: TextStyle(
                                color: palette.text,
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleSmall
                                      ?.copyWith(
                                        color: palette.text,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                                if (person.tag?.trim().isNotEmpty == true)
                                  Text(
                                    person.tag!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: secondary?.copyWith(
                                      color: palette.text2,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                const SizedBox(height: 3),
                                Text(
                                  status,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: secondary?.copyWith(
                                    color: statusColor,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                if (person.remaining > 0 && due != null) ...[
                                  const SizedBox(height: 5),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: days != null && days < 0
                                          ? palette.out.text.withValues(
                                              alpha: .1,
                                            )
                                          : days != null && days <= 7
                                          ? palette.brand
                                          : palette.brand.withValues(alpha: .1),
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Text(
                                      '${widget.direction == MoneyDirection.given ? 'Receive' : 'Pay'} · ${_moneyDatedDue(due, DateTime.now())}',
                                      maxLines: 2,
                                      style: TextStyle(
                                        color: dueColor,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 5),
                                Wrap(
                                  spacing: 3,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      '${person.records.length} ${person.records.length == 1 ? 'record' : 'records'}',
                                      style: secondary?.copyWith(
                                        color: palette.text,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text('·', style: secondary),
                                    Text(
                                      widget.lastReminded == null
                                          ? 'Not reminded yet'
                                          : remindedAgo(
                                              widget.lastReminded!,
                                              DateTime.now(),
                                            ),
                                      style: secondary?.copyWith(
                                        color: widget.lastReminded == null
                                            ? palette.text2
                                            : palette.brand,
                                        fontWeight: widget.lastReminded == null
                                            ? FontWeight.w500
                                            : FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ),
                                if (person.repaid > 0) ...[
                                  const SizedBox(height: 3),
                                  Wrap(
                                    spacing: 3,
                                    children: [
                                      AmountText(
                                        person.repaid,
                                        style: secondary?.copyWith(
                                          color: palette.incoming.text,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text('of', style: secondary),
                                      AmountText(
                                        person.total,
                                        style: secondary,
                                      ),
                                      Text(
                                        widget.direction == MoneyDirection.given
                                            ? 'received'
                                            : 'repaid',
                                        style: secondary,
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerRight,
                                  child: AmountText(
                                    person.remaining > 0
                                        ? person.remaining
                                        : person.repaid,
                                    maxLines: 1,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                          color: person.remaining == 0
                                              ? _moneyMuted(context)
                                              : widget.direction ==
                                                    MoneyDirection.given
                                              ? palette.incoming.text
                                              : palette.out.text,
                                        ),
                                  ),
                                ),
                                if (person.remaining > 0)
                                  Text(
                                    'Outstanding',
                                    style: secondary?.copyWith(
                                      color: palette.text,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                if (person.remaining == 0 &&
                                    person.settledOn != null)
                                  Text(
                                    'Settled ${DateFormat('d MMM').format(person.settledOn!)}',
                                    textAlign: TextAlign.end,
                                    maxLines: 2,
                                    style: secondary,
                                  ),
                                if (widget.onRemind != null ||
                                    widget.onPay != null) ...[
                                  const SizedBox(height: 8),
                                  widget.onRemind != null
                                      ? _MoneyRemindButton(
                                          onPressed: widget.onRemind!,
                                        )
                                      : _MoneyPayButton(
                                          onPressed: widget.onPay!,
                                        ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      label: 'Open ${person.displayLabel} records',
                      child: Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: _moneyMuted(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class MoneyPersonScreen extends ConsumerStatefulWidget {
  const MoneyPersonScreen(
    this.personName,
    this.direction, {
    super.key,
    this.personTag,
  });
  final String personName;
  final MoneyDirection direction;
  final String? personTag;

  @override
  ConsumerState<MoneyPersonScreen> createState() => _MoneyPersonScreenState();
}

class _MoneyPersonScreenState extends ConsumerState<MoneyPersonScreen> {
  bool _timeline = false;
  final Set<int> _settlingRecordIds = <int>{};

  Future<MoneyRecordDetail?> _chooseRecord(
    List<MoneyRecordDetail> records,
  ) async {
    if (records.length == 1) return records.first;
    return showModalBottomSheet<MoneyRecordDetail>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Choose a record')),
            for (final detail in records)
              ListTile(
                title: AmountText(detail.summary.remainingAmountPaise),
                subtitle: Text(
                  'Recorded ${formatDate(detail.record.recordDate)} · ${detail.record.dueDate == null ? 'No due date' : 'Due ${formatDate(detail.record.dueDate!)}'}${detail.record.notes?.trim().isNotEmpty == true ? '\n${detail.record.notes!.trim()}' : ''}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () => Navigator.pop(sheet, detail),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(moneyRecordsProvider);
    return AsyncView(
      value: items,
      builder: (all) {
        final records =
            all
                .where(
                  (item) =>
                      item.record.direction == widget.direction &&
                      _moneyPersonKey(
                            item.record.personName,
                            item.record.personTag,
                          ) ==
                          _moneyPersonKey(widget.personName, widget.personTag),
                )
                .toList()
              ..sort(
                (a, b) => (a.record.dueDate ?? DateTime(9999)).compareTo(
                  b.record.dueDate ?? DateTime(9999),
                ),
              );
        final open = records
            .where((item) => item.summary.remainingAmountPaise > 0)
            .toList();
        final settled = records
            .where((item) => item.summary.remainingAmountPaise == 0)
            .toList();
        final person = _PersonBalance(
          widget.personName,
          records,
          tag: widget.personTag,
        );
        final colors = AppTheme.homePaletteOf(context);
        final oldestOpen = [...open]
          ..sort((a, b) => a.record.recordDate.compareTo(b.record.recordDate));
        final repayment = oldestOpen.firstOrNull;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              widget.personTag?.trim().isNotEmpty == true
                  ? '${displayName(widget.personName)} · ${widget.personTag}'
                  : displayName(widget.personName),
            ),
            actions: [
              if (records.isNotEmpty)
                PopupMenuButton<String>(
                  tooltip: 'Person actions',
                  onSelected: (action) async {
                    final detail = await _chooseRecord(records);
                    if (!mounted || !context.mounted || detail == null) return;
                    if (action == 'edit') {
                      openFinanceSheet(
                        context,
                        MoneyFormSheet(record: detail.record),
                      );
                    } else {
                      await _delete(detail);
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit')),
                    PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
            ],
          ),
          body: records.isEmpty
              ? const EmptyState(
                  icon: Icons.person_outline,
                  title: 'No records',
                  message: 'There are no records for this person.',
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppTheme.homePaletteOf(context).surfaceAlt,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Balance remaining',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: _moneyMuted(context),
                                          ),
                                    ),
                                    AmountText(
                                      person.remaining,
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineSmall
                                          ?.copyWith(
                                            fontSize: 32,
                                            fontWeight: FontWeight.w800,
                                            color:
                                                widget.direction ==
                                                    MoneyDirection.given
                                                ? AppTheme.homePaletteOf(
                                                    context,
                                                  ).incoming.text
                                                : AppTheme.homePaletteOf(
                                                    context,
                                                  ).out.text,
                                          ),
                                    ),
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 14,
                                      runSpacing: 4,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.pending_actions_outlined,
                                              size: 16,
                                              color: colors.brand,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '${open.length}',
                                              style: TextStyle(
                                                color: colors.text,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            Text(
                                              ' open',
                                              style: TextStyle(
                                                color: colors.text2,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ],
                                        ),
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.check_circle_outline,
                                              size: 16,
                                              color: colors.incoming.text,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '${settled.length}',
                                              style: TextStyle(
                                                color: colors.text,
                                                fontSize: 15,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            Text(
                                              ' settled',
                                              style: TextStyle(
                                                color: colors.text2,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              RepaintBoundary(
                                child: MiniProgressRing(
                                  progress: person.total == 0
                                      ? 0
                                      : person.repaid / person.total,
                                  size: 52,
                                  strokeWidth: 5,
                                  color:
                                      widget.direction == MoneyDirection.given
                                      ? AppTheme.homePaletteOf(
                                          context,
                                        ).incoming.graphic
                                      : AppTheme.homePaletteOf(
                                          context,
                                        ).out.graphic,
                                  backgroundColor: _moneyBorder(context),
                                  child: Center(
                                    child: Text(
                                      '${person.total == 0 ? 0 : (person.repaid * 100 / person.total).round()}%',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: _SummaryValue(
                                  label:
                                      widget.direction == MoneyDirection.given
                                      ? 'Lent'
                                      : 'Borrowed',
                                  value: person.total,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _SummaryValue(
                                  label:
                                      widget.direction == MoneyDirection.given
                                      ? 'Received'
                                      : 'Repaid',
                                  value: person.repaid,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        for (final (value, label) in const [
                          (false, 'Records'),
                          (true, 'Timeline'),
                        ])
                          Expanded(
                            child: InkWell(
                              onTap: () => setState(() => _timeline = value),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          value
                                              ? Icons.timeline_outlined
                                              : Icons.receipt_long_outlined,
                                          size: 18,
                                          color: _timeline == value
                                              ? _moneyInk(context)
                                              : _moneyMuted(context),
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          label,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                color: _timeline == value
                                                    ? _moneyInk(context)
                                                    : _moneyMuted(context),
                                                fontWeight: _timeline == value
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                              ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Container(
                                      height: 2,
                                      color: _timeline == value
                                          ? _moneyInk(context)
                                          : Colors.transparent,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_timeline)
                      _PersonTimeline(
                        records: records,
                        onEdit: (item) => openFinanceSheet(
                          context,
                          MoneyFormSheet(record: item.record),
                        ),
                        onDelete: _delete,
                      )
                    else ...[
                      for (final item in open)
                        _PersonRecordRow(
                          key: ValueKey(
                            '${item.record.id}:${item.repayments.length}',
                          ),
                          detail: item,
                          onSettle: _settlingRecordIds.contains(item.record.id)
                              ? null
                              : () => _settle(item),
                          onExtend: () => _extend(item),
                          onEdit: () => openFinanceSheet(
                            context,
                            MoneyFormSheet(record: item.record),
                          ),
                        ),
                      if (settled.isNotEmpty)
                        ExpansionTile(
                          title: Text('Settled (${settled.length})'),
                          children: [
                            for (final item in settled)
                              _PersonRecordRow(
                                key: ValueKey('settled:${item.record.id}'),
                                detail: item,
                                settled: true,
                                onSettle:
                                    _settlingRecordIds.contains(item.record.id)
                                    ? null
                                    : () => _settle(item),
                                onExtend: () => _extend(item),
                                onEdit: () => openFinanceSheet(
                                  context,
                                  MoneyFormSheet(record: item.record),
                                ),
                              ),
                          ],
                        ),
                    ],
                    const SizedBox(height: 16),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 8, 0, 0),
                      child: _MoneyRepaymentTrend(
                        records: records,
                        direction: widget.direction,
                      ),
                    ),
                    _RepaymentCadence(records: records),
                  ],
                ),
          bottomNavigationBar: repayment == null
              ? null
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    border: Border(
                      top: BorderSide(color: _moneyBorder(context)),
                    ),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(52),
                                backgroundColor: _moneyInk(context),
                                foregroundColor: AppTheme.homePaletteOf(
                                  context,
                                ).bg,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                              ),
                              onPressed: () async {
                                final detail = await _chooseRecord(open);
                                if (mounted && detail != null) {
                                  _addRepayment(detail);
                                }
                              },
                              icon: const Icon(Icons.add),
                              label: const Text('Record payment'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          if (widget.direction == MoneyDirection.given)
                            IconButton.outlined(
                              tooltip: 'Remind on WhatsApp',
                              onPressed: () => _sendReminder(repayment),
                              icon: const Icon(Icons.phone_in_talk_outlined),
                            )
                          else
                            IconButton.outlined(
                              tooltip: 'Pay with UPI',
                              onPressed: () async {
                                final detail = await _chooseRecord(open);
                                if (context.mounted && detail != null) {
                                  await _payBorrowedRecord(context, detail);
                                }
                              },
                              icon: const Icon(Icons.north_east),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        );
      },
    );
  }

  Future<void> _sendReminder(MoneyRecordDetail detail) async {
    await _shareMoneyReminder(context, detail);
  }

  void _addRepayment(MoneyRecordDetail detail) => openFinanceSheet(
    context,
    RepaymentSheet(
      recordId: detail.record.id,
      remainingPaise: detail.summary.remainingAmountPaise,
    ),
  );

  Future<void> _settle(MoneyRecordDetail detail) async {
    if (_settlingRecordIds.contains(detail.record.id)) return;
    var confirmedOnce = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Settle this record?'),
        content: const Text(
          'Record the full remaining amount as repaid? This does not transfer money.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (confirmedOnce) return;
              confirmedOnce = true;
              Navigator.pop(dialog, true);
            },
            child: const Text('Settle'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _settlingRecordIds.add(detail.record.id));
    try {
      await ref
          .read(financeRepositoryProvider)
          .addRepayment(
            detail.record.id,
            detail.summary.remainingAmountPaise,
            'Settled in full',
            DateTime.now(),
          );
    } catch (error, stackTrace) {
      debugPrint('Money settlement failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not settle this record. Check its balance and try again.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _settlingRecordIds.remove(detail.record.id));
    }
  }

  Future<void> _extend(MoneyRecordDetail detail) async {
    final choice = await showModalBottomSheet<int>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Extend due date')),
            ListTile(
              title: const Text('+7 days'),
              onTap: () => Navigator.pop(sheet, 7),
            ),
            ListTile(
              title: const Text('+30 days'),
              onTap: () => Navigator.pop(sheet, 30),
            ),
            ListTile(
              title: const Text('Custom date'),
              onTap: () => Navigator.pop(sheet, 0),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    final due = detail.record.dueDate;
    final base = due != null && due.isAfter(DateTime.now())
        ? due
        : DateTime.now();
    final date = choice == 0
        ? await pickAppDate(context, base)
        : DateTime(base.year, base.month, base.day + choice);
    if (date != null && mounted) {
      await ref
          .read(financeRepositoryProvider)
          .updateMoneyDueDate(detail.record.id, date);
    }
  }

  Future<void> _delete(MoneyRecordDetail detail) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Delete record?'),
        content: const Text('The record will move to the Recycle bin.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref
          .read(financeRepositoryProvider)
          .deleteMoneyRecord(detail.record.id);
    }
  }
}

class _PersonEvent {
  _PersonEvent(this.detail, this.payment, this.date, this.amount);
  final MoneyRecordDetail detail;
  final MoneyRepayment? payment;
  final DateTime date;
  final int amount;
  int running = 0;

  bool get incoming => payment == null
      ? detail.record.direction == MoneyDirection.borrowed
      : detail.record.direction == MoneyDirection.given;
}

class _PersonTimeline extends ConsumerWidget {
  const _PersonTimeline({
    required this.records,
    required this.onEdit,
    required this.onDelete,
  });
  final List<MoneyRecordDetail> records;
  final ValueChanged<MoneyRecordDetail> onEdit;
  final ValueChanged<MoneyRecordDetail> onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = AppTheme.homePaletteOf(context);
    final events = <_PersonEvent>[];
    for (final detail in records) {
      var remaining = detail.record.amountPaise;
      final created = _PersonEvent(
        detail,
        null,
        detail.record.recordDate,
        detail.record.amountPaise,
      )..running = remaining;
      events.add(created);
      final repayments = [...detail.repayments]
        ..sort((a, b) => a.id.compareTo(b.id));
      for (final payment in repayments) {
        remaining = (remaining - payment.amountPaise).clamp(
          0,
          detail.record.amountPaise,
        );
        events.add(
          _PersonEvent(detail, payment, payment.paidOn, -payment.amountPaise)
            ..running = remaining,
        );
      }
    }
    events.sort((a, b) {
      final byDate = a.date.compareTo(b.date);
      if (byDate != 0) return byDate;
      if (a.payment == null) return -1;
      if (b.payment == null) return 1;
      return a.payment!.id.compareTo(b.payment!.id);
    });
    final methods = {
      for (final method
          in ref.watch(paymentMethodsProvider).valueOrNull ??
              const <PaymentMethod>[])
        method.id: method.label,
    };
    final today = DateUtils.dateOnly(DateTime.now());
    final ordered = events.reversed.toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, event) in ordered.indexed) ...[
          if (index == 0 ||
              DateUtils.dateOnly(ordered[index - 1].date) !=
                  DateUtils.dateOnly(event.date))
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Text(
                today.difference(DateUtils.dateOnly(event.date)).inDays == 0
                    ? 'Today'
                    : today.difference(DateUtils.dateOnly(event.date)).inDays ==
                          1
                    ? 'Yesterday'
                    : formatDate(event.date),
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ListTile(
            dense: true,
            visualDensity: VisualDensity.compact,
            contentPadding: EdgeInsets.zero,
            leading: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: event.incoming ? colors.incoming.tint : colors.out.tint,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(
                event.payment == null
                    ? Icons.account_balance_wallet_outlined
                    : Icons.check_rounded,
                size: 19,
                color: event.incoming ? colors.incoming.text : colors.out.text,
              ),
            ),
            title: Text(
              event.payment == null
                  ? event.detail.record.direction == MoneyDirection.given
                        ? 'You lent money'
                        : 'You borrowed money'
                  : event.detail.record.direction == MoneyDirection.given
                  ? '${displayName(event.detail.record.personName)} repaid'
                  : 'You repaid',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colors.text,
                fontWeight: FontWeight.w700,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${formatDateTime(event.date)} · ${event.payment == null ? methods[event.detail.record.paymentMethodId] ?? 'Method not recorded' : 'Method not recorded'}',
                  style: TextStyle(color: colors.text2, fontSize: 13),
                ),
                if (DateUtils.dateOnly(
                  event.detail.record.recordDate,
                ).isAfter(today))
                  StatusPill(
                    label: 'Future date',
                    color: AppTheme.colorsOf(context).emi,
                  ),
                if ((event.payment == null
                            ? event.detail.record.notes
                            : event.payment!.notes)
                        ?.isNotEmpty ==
                    true)
                  _MoneyNotePreview(
                    key: ValueKey(
                      'timeline-note:${event.detail.record.id}:${event.payment?.id ?? 0}',
                    ),
                    note: (event.payment == null
                        ? event.detail.record.notes
                        : event.payment!.notes)!,
                  ),
                Row(
                  children: [
                    Text(
                      'Balance after: ',
                      style: TextStyle(color: colors.text2, fontSize: 13),
                    ),
                    AmountText(
                      event.running,
                      style: TextStyle(
                        color: colors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  event.incoming ? '+' : '−',
                  style: TextStyle(
                    color: event.incoming
                        ? colors.incoming.text
                        : colors.out.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                AmountText(
                  event.amount.abs(),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: event.incoming
                        ? colors.incoming.text
                        : colors.out.text,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            onTap: () => showModalBottomSheet<void>(
              context: context,
              builder: (sheet) => SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      title: Text(
                        event.payment == null ? 'Record' : 'Repayment',
                      ),
                      subtitle: Text(
                        'Amount ${formatMoney(event.amount.abs())}',
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.edit_outlined),
                      title: const Text('Edit record'),
                      onTap: () {
                        Navigator.pop(sheet);
                        onEdit(event.detail);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.note_add_outlined),
                      title: const Text('Add note to record'),
                      onTap: () {
                        Navigator.pop(sheet);
                        onEdit(event.detail);
                      },
                    ),
                    ListTile(
                      leading: const Icon(Icons.delete_outline),
                      title: const Text('Delete record to Recycle bin'),
                      onTap: () {
                        Navigator.pop(sheet);
                        onDelete(event.detail);
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _MoneyRepaymentTrend extends ConsumerStatefulWidget {
  const _MoneyRepaymentTrend({required this.records, required this.direction});

  final List<MoneyRecordDetail> records;
  final MoneyDirection direction;

  @override
  ConsumerState<_MoneyRepaymentTrend> createState() =>
      _MoneyRepaymentTrendState();
}

class _MoneyRepaymentTrendState extends ConsumerState<_MoneyRepaymentTrend> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final privacy = ref.watch(privacyModeProvider).enabled;
    final now = DateTime.now();
    final months = List.generate(
      6,
      (index) => DateTime(now.year, now.month - 5 + index),
    );
    final totals = <int>[
      for (final month in months)
        widget.records.fold<int>(
          0,
          (sum, record) =>
              sum +
              record.repayments
                  .where(
                    (payment) =>
                        payment.paidOn.year == month.year &&
                        payment.paidOn.month == month.month,
                  )
                  .fold<int>(
                    0,
                    (total, payment) => total + payment.amountPaise,
                  ),
        ),
    ];
    final largest = totals.fold<int>(0, (a, b) => a > b ? a : b);
    if (largest == 0) return const SizedBox.shrink();
    final selected = _selected ?? totals.lastIndexWhere((value) => value > 0);
    final colors = AppTheme.homePaletteOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.direction == MoneyDirection.given
                ? 'Received over time'
                : 'Repaid over time',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: colors.text,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          RepaintBoundary(
            child: SizedBox(
              height: 88,
              child: Row(
                children: [
                  for (var index = 0; index < months.length; index++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        label:
                            '${DateFormat('MMMM yyyy').format(months[index])}, ${privacy ? 'amount hidden' : formatMoney(totals[index])} ${widget.direction == MoneyDirection.given ? 'received' : 'repaid'}',
                        child: InkWell(
                          onTap: () => setState(() => _selected = index),
                          borderRadius: BorderRadius.circular(8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Container(
                                width: 14,
                                height: totals[index] == 0
                                    ? 4
                                    : 8 + 48 * totals[index] / largest,
                                decoration: BoxDecoration(
                                  color: totals[index] == 0
                                      ? colors.line
                                      : index == selected
                                      ? _moneyAccent(context)
                                      : _moneyAccent(
                                          context,
                                        ).withValues(alpha: .45),
                                  borderRadius: BorderRadius.circular(7),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                DateFormat('MMM').format(months[index]),
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      fontSize: 12,
                                      color: index == selected
                                          ? colors.text
                                          : colors.text2,
                                      fontWeight: index == selected
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                DateFormat('MMMM yyyy').format(months[selected]),
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.text2),
              ),
              const Spacer(),
              AmountText(
                totals[selected],
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colors.text,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RepaymentCadence extends StatelessWidget {
  const _RepaymentCadence({required this.records});
  final List<MoneyRecordDetail> records;

  @override
  Widget build(BuildContext context) {
    final intervals = <int>[
      for (final detail in records)
        for (final payment in detail.repayments)
          payment.paidOn
              .difference(detail.record.recordDate)
              .inDays
              .clamp(0, 36500),
    ];
    if (intervals.length < 2) return const SizedBox.shrink();
    final days = (intervals.reduce((a, b) => a + b) / intervals.length).round();
    return Text(
      'Usually repays within $days ${days == 1 ? 'day' : 'days'}',
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

class _MoneyNotePreview extends StatefulWidget {
  const _MoneyNotePreview({super.key, required this.note});

  final String note;

  @override
  State<_MoneyNotePreview> createState() => _MoneyNotePreviewState();
}

class _MoneyNotePreviewState extends State<_MoneyNotePreview> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Semantics(
        button: true,
        label: _expanded ? 'Collapse note' : 'Read full note',
        child: Material(
          color: colors.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.sticky_note_2_outlined,
                    size: 18,
                    color: colors.text2,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Note',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(
                                color: colors.text2,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          widget.note.trim(),
                          maxLines: _expanded ? null : 2,
                          overflow: _expanded
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: colors.text,
                                fontSize: 13,
                                height: 1.35,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _expanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    size: 20,
                    color: colors.text2,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PersonRecordRow extends StatelessWidget {
  const _PersonRecordRow({
    super.key,
    required this.detail,
    required this.onSettle,
    required this.onExtend,
    required this.onEdit,
    this.settled = false,
  });

  final MoneyRecordDetail detail;
  final bool settled;
  final VoidCallback? onSettle;
  final VoidCallback onExtend;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final summary = detail.summary;
    final colors = AppTheme.homePaletteOf(context);
    final due = detail.record.dueDate;
    final dueDays = due == null
        ? null
        : DateUtils.dateOnly(
            due,
          ).difference(DateUtils.dateOnly(DateTime.now())).inDays;
    final status = settled
        ? 'Settled'
        : summary.repaidAmountPaise > 0
        ? 'Partly paid'
        : detail.record.dueDate != null &&
              DateUtils.dateOnly(
                detail.record.dueDate!,
              ).isBefore(DateUtils.dateOnly(DateTime.now()))
        ? 'Overdue'
        : 'Unpaid';
    final statusColor = switch (status) {
      'Settled' => AppTheme.homePaletteOf(context).incoming.text,
      'Overdue' => AppTheme.homePaletteOf(context).out.text,
      'Partly paid' => _moneyAccent(context),
      _ => AppTheme.homePaletteOf(context).brand,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 12),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: AppTheme.homePaletteOf(context).line),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${detail.record.direction == MoneyDirection.given ? 'Lent' : 'Borrowed'} · ${formatDate(detail.record.recordDate)}',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colors.text2,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      AmountText(
                        detail.record.amountPaise,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: colors.text,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Text(
                    status,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: statusColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Edit this record',
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 20),
                ),
                if (!settled)
                  PopupMenuButton<String>(
                    tooltip: 'Record actions',
                    onSelected: (action) {
                      if (action == 'settle') {
                        onSettle?.call();
                      } else {
                        onExtend();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'settle',
                        enabled: onSettle != null,
                        child: const Text('Settle record'),
                      ),
                      const PopupMenuItem(
                        value: 'extend',
                        child: Text('Extend due date'),
                      ),
                    ],
                  ),
              ],
            ),
            if (!settled) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Text(
                    'Outstanding',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.text2,
                      fontSize: 13,
                    ),
                  ),
                  const Spacer(),
                  AmountText(
                    summary.remainingAmountPaise,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: _moneyAccent(context),
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 3),
            Text(
              due == null
                  ? 'No due date'
                  : 'Due ${_moneyDatedDue(due, DateTime.now())}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: dueDays == null
                    ? colors.text2
                    : dueDays < 0
                    ? colors.out.text
                    : dueDays <= 7
                    ? colors.brand
                    : colors.text2,
                fontSize: 13,
                fontWeight: dueDays != null && dueDays <= 7
                    ? FontWeight.w700
                    : FontWeight.w500,
              ),
            ),
            if (detail.record.notes?.trim().isNotEmpty == true)
              _MoneyNotePreview(
                key: ValueKey('record-note:${detail.record.id}'),
                note: detail.record.notes!,
              ),
          ],
        ),
      ),
    );
  }
}

class MoneyDetailScreen extends ConsumerWidget {
  const MoneyDetailScreen(this.id, {super.key});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(financeRepositoryProvider);
    return StreamBuilder<MoneyRecordDetail?>(
      stream: repo.watchMoneyDetail(id),
      builder: (context, snapshot) {
        final detail = snapshot.data;
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: const Text('Money')),
            body: const Center(
              child: Text('Could not load this money record.'),
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(displayName(detail?.record.personName ?? 'Money')),
            actions: [
              if (detail != null)
                IconButton(
                  tooltip: 'Edit',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => openFinanceSheet(
                    context,
                    MoneyFormSheet(record: detail.record),
                  ),
                ),
              IconButton(
                tooltip: 'Delete',
                icon: const Icon(Icons.delete_outline),
                onPressed: detail == null
                    ? null
                    : () async {
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text(
                              'Delete ${displayName(detail.record.personName)}\'s record?',
                            ),
                            content: const Text(
                              'This permanently deletes the record and its repayment details. A deletion entry will remain in Activity History.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context, false),
                                child: const Text('Cancel'),
                              ),
                              FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Theme.of(
                                    context,
                                  ).colorScheme.error,
                                  foregroundColor: Theme.of(
                                    context,
                                  ).colorScheme.onError,
                                ),
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('Delete record'),
                              ),
                            ],
                          ),
                        );
                        if (confirmed != true) return;
                        await repo.deleteMoneyRecord(id);
                        if (context.mounted) Navigator.pop(context);
                      },
              ),
            ],
          ),
          body: detail == null
              ? Center(
                  child: snapshot.hasData
                      ? const Text('Record not found')
                      : const CircularProgressIndicator(),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: _moneySurface(context),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _headline(detail),
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Repayment progress · ${detail.record.amountPaise == 0 ? 0 : (detail.summary.repaidAmountPaise * 100 / detail.record.amountPaise).round()}%',
                                  style: Theme.of(context).textTheme.bodySmall
                                      ?.copyWith(color: _moneyMuted(context)),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _MoneyProgressTicks(
                                progress: detail.record.amountPaise == 0
                                    ? 0
                                    : detail.summary.repaidAmountPaise /
                                          detail.record.amountPaise,
                                verb:
                                    detail.record.direction ==
                                        MoneyDirection.given
                                    ? 'received'
                                    : 'repaid',
                                color:
                                    detail.record.direction ==
                                        MoneyDirection.given
                                    ? AppTheme.homePaletteOf(
                                        context,
                                      ).incoming.graphic
                                    : AppTheme.homePaletteOf(
                                        context,
                                      ).out.graphic,
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              Expanded(
                                child: _SummaryValue(
                                  label:
                                      detail.record.direction ==
                                          MoneyDirection.given
                                      ? 'Received'
                                      : 'Paid',
                                  value: detail.summary.repaidAmountPaise,
                                ),
                              ),
                              Expanded(
                                child: _SummaryValue(
                                  label: 'Remaining',
                                  value: detail.summary.remainingAmountPaise,
                                ),
                              ),
                              Expanded(
                                child: _SummaryValue(
                                  label: 'Original',
                                  value: detail.record.amountPaise,
                                ),
                              ),
                            ],
                          ),
                          if (detail.record.dueDate != null) ...[
                            const SizedBox(height: 14),
                            Text(
                              'Due ${formatDate(detail.record.dueDate!)}',
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: AppTheme.colorsOf(
                                      context,
                                    ).secondaryText,
                                  ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'History',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 14),
                    _MoneyTimeline(detail: detail),
                  ],
                ),
          bottomNavigationBar:
              detail == null || detail.summary.remainingAmountPaise == 0
              ? null
              : SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(52),
                              shape: const StadiumBorder(),
                              backgroundColor: _moneyInk(context),
                              foregroundColor: AppTheme.homePaletteOf(
                                context,
                              ).bg,
                            ),
                            onPressed: () => openFinanceSheet(
                              context,
                              RepaymentSheet(
                                recordId: id,
                                remainingPaise:
                                    detail.summary.remainingAmountPaise,
                              ),
                            ),
                            icon: const Icon(Icons.add),
                            label: const Text('Add repayment'),
                          ),
                        ),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 4,
                          children: [
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: _moneyAccent(context),
                              ),
                              onPressed: () =>
                                  _settleFully(context, ref, detail),
                              child: const Text('Settle fully'),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: _moneyAccent(context),
                              ),
                              onPressed: () =>
                                  _extendDueDate(context, ref, detail),
                              child: const Text('Extend due date'),
                            ),
                            if (detail.record.direction == MoneyDirection.given)
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: _moneyAccent(context),
                                ),
                                onPressed: () => _sendReminder(context, detail),
                                icon: const Icon(
                                  Icons.share_outlined,
                                  size: 18,
                                ),
                                label: const Text('Send reminder'),
                              )
                            else
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: AppTheme.homePaletteOf(
                                    context,
                                  ).out.text,
                                ),
                                onPressed: () =>
                                    _payBorrowedRecord(context, detail),
                                icon: const Icon(Icons.north_east, size: 18),
                                label: const Text('Pay with UPI'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }

  String _headline(MoneyRecordDetail detail) {
    if (detail.summary.remainingAmountPaise == 0) {
      return detail.record.direction == MoneyDirection.given
          ? '${displayName(detail.record.personName)} has settled this record'
          : 'You settled your balance with ${displayName(detail.record.personName)}';
    }
    final due = detail.record.dueDate;
    final relative = due == null ? null : relativeDueText(due, DateTime.now());
    final when = relative == null
        ? ''
        : relative.startsWith('Overdue')
        ? ' · ${relative.toLowerCase()}'
        : relative.startsWith('Due')
        ? ' · ${relative.toLowerCase()}'
        : ' · due $relative';
    if (detail.record.direction == MoneyDirection.given) {
      return '${displayName(detail.record.personName)} owes you ${formatMoney(detail.summary.remainingAmountPaise)}$when';
    }
    return 'You owe ${displayName(detail.record.personName)} ${formatMoney(detail.summary.remainingAmountPaise)}$when';
  }

  Future<void> _settleFully(
    BuildContext context,
    WidgetRef ref,
    MoneyRecordDetail detail,
  ) async {
    var confirmedOnce = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Settle this record?'),
        content: Text(
          'Record ${formatMoney(detail.summary.remainingAmountPaise)} as repaid in full? This does not transfer money.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (confirmedOnce) return;
              confirmedOnce = true;
              Navigator.pop(context, true);
            },
            child: const Text('Settle fully'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await ref
          .read(financeRepositoryProvider)
          .addRepayment(
            id,
            detail.summary.remainingAmountPaise,
            'Settled in full',
            DateTime.now(),
          );
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not settle record: $error')),
        );
      }
    }
  }

  Future<void> _extendDueDate(
    BuildContext context,
    WidgetRef ref,
    MoneyRecordDetail detail,
  ) async {
    final choice = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Extend due date')),
            ListTile(
              title: const Text('+7 days'),
              onTap: () => Navigator.pop(context, 7),
            ),
            ListTile(
              title: const Text('+30 days'),
              onTap: () => Navigator.pop(context, 30),
            ),
            ListTile(
              title: const Text('Custom date'),
              onTap: () => Navigator.pop(context, 0),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    final base =
        detail.record.dueDate != null &&
            detail.record.dueDate!.isAfter(DateTime.now())
        ? detail.record.dueDate!
        : DateTime.now();
    final date = choice == 0
        ? await pickAppDate(context, base)
        : DateTime(base.year, base.month, base.day + choice);
    if (date == null) return;
    try {
      await ref.read(financeRepositoryProvider).updateMoneyDueDate(id, date);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not extend due date: $error')),
        );
      }
    }
  }

  Future<void> _sendReminder(
    BuildContext context,
    MoneyRecordDetail detail,
  ) async {
    var message =
        'Hi ${displayName(detail.record.personName)}, a gentle reminder about ${formatMoney(detail.summary.remainingAmountPaise)}${detail.record.dueDate == null ? '' : ' due on ${formatDate(detail.record.dueDate!)}'}. Thank you!';
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send reminder'),
        content: TextFormField(
          initialValue: message,
          onChanged: (value) => message = value,
          minLines: 3,
          maxLines: 6,
          decoration: financeFieldDecoration(context),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, message.trim()),
            child: const Text('Share'),
          ),
        ],
      ),
    );
    if (text == null || text.isEmpty || !context.mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open sharing.')),
        );
      }
    }
  }
}

class _MoneyTimeline extends StatelessWidget {
  const _MoneyTimeline({required this.detail});
  final MoneyRecordDetail detail;

  @override
  Widget build(BuildContext context) {
    final repayments = [...detail.repayments]
      ..sort((a, b) {
        final byDate = a.paidOn.compareTo(b.paidOn);
        return byDate == 0 ? a.id.compareTo(b.id) : byDate;
      });
    var remaining = detail.record.amountPaise;
    final nodes = <Widget>[
      _MoneyTimelineNode(
        icon: Icons.add_circle_outline,
        title: 'Record created',
        amount: detail.record.amountPaise,
        remaining: remaining,
        date: detail.record.recordDate,
        note: detail.record.notes,
        last: repayments.isEmpty,
      ),
    ];
    for (var index = 0; index < repayments.length; index++) {
      final payment = repayments[index];
      remaining -= payment.amountPaise;
      nodes.add(
        _MoneyTimelineNode(
          icon: Icons.check_circle_outline,
          title: detail.record.direction == MoneyDirection.given
              ? 'Repayment received'
              : 'Repayment paid',
          amount: payment.amountPaise,
          remaining: remaining,
          date: payment.paidOn,
          note: payment.notes,
          last: index == repayments.length - 1,
        ),
      );
    }
    return Column(children: nodes);
  }
}

class _MoneyTimelineNode extends StatelessWidget {
  const _MoneyTimelineNode({
    required this.icon,
    required this.title,
    required this.amount,
    required this.remaining,
    required this.date,
    required this.note,
    required this.last,
  });
  final IconData icon;
  final String title;
  final int amount;
  final int remaining;
  final DateTime date;
  final String? note;
  final bool last;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (!last)
        Positioned(
          left: 14,
          top: 22,
          bottom: 0,
          child: Container(width: 2, color: _moneyBorder(context)),
        ),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 30,
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: AppTheme.homePaletteOf(context).surfaceAlt,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 17, color: _moneyAccent(context)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w800),
                        ),
                      ),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: AmountText(
                            amount,
                            style: Theme.of(context).textTheme.titleSmall
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    formatDateTime(date),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTheme.colorsOf(context).secondaryText,
                    ),
                  ),
                  if (note?.isNotEmpty == true) ...[
                    const SizedBox(height: 4),
                    Text(note!, style: Theme.of(context).textTheme.bodySmall),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    '${formatMoney(remaining)} remaining',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppTheme.colorsOf(context).secondaryText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ],
  );
}

(String, String) _splitMoneyPersonLabel(String value) {
  final match = RegExp(r'^(.*?) \(([^()]+)\)$').firstMatch(value);
  return match == null ? (value, '') : (match.group(1)!, match.group(2)!);
}

class MoneyFormSheet extends ConsumerStatefulWidget {
  const MoneyFormSheet({
    super.key,
    this.record,
    this.initialAmount,
    this.initialDirection,
    this.initialPerson,
    this.initialPersonTag,
    this.initialDueDate,
  });

  final MoneyRecord? record;
  final String? initialAmount;
  final MoneyDirection? initialDirection;
  final String? initialPerson;
  final String? initialPersonTag;
  final DateTime? initialDueDate;

  @override
  ConsumerState<MoneyFormSheet> createState() => _MoneyFormSheetState();
}

class _MoneyFormSheetState extends ConsumerState<MoneyFormSheet> {
  final _formKey = GlobalKey<FormState>();
  bool _submitting = false;
  bool _checkingIdentity = false;
  int _step = 0;
  late bool _personChosenFromExisting = widget.initialPerson != null;
  late bool _showPersonLabel =
      widget.record?.personTag?.isNotEmpty == true ||
      widget.initialPersonTag?.isNotEmpty == true ||
      _splitMoneyPersonLabel(
        widget.record?.personName ?? widget.initialPerson ?? '',
      ).$2.isNotEmpty;
  late final _person = TextEditingController(
    text: _splitMoneyPersonLabel(
      widget.record?.personName ?? widget.initialPerson ?? '',
    ).$1,
  );
  late final _personIdentifier = TextEditingController(
    text:
        widget.record?.personTag ??
        widget.initialPersonTag ??
        _splitMoneyPersonLabel(
          widget.record?.personName ?? widget.initialPerson ?? '',
        ).$2,
  );
  final _phone = TextEditingController();
  final _upiId = TextEditingController();
  bool _phoneLoaded = false;
  bool _upiLoaded = false;
  late final _amount = TextEditingController(
    text:
        widget.initialAmount ??
        (widget.record == null ? '' : rupeesText(widget.record!.amountPaise)),
  );
  late final _notes = TextEditingController(text: widget.record?.notes ?? '');
  late MoneyDirection _direction =
      widget.initialDirection ??
      widget.record?.direction ??
      MoneyDirection.given;
  late DateTime _date = widget.record?.recordDate ?? DateTime.now();
  DateTime? _due;
  late int? _paymentMethodId = widget.record?.paymentMethodId;
  String _selectedPayment = 'CASH';

  @override
  void initState() {
    super.initState();
    _due = widget.record?.dueDate ?? widget.initialDueDate;
    final name = widget.record?.personName ?? widget.initialPerson;
    if (name != null) _loadPhoneFor(name);
  }

  String get _savedPersonName => _person.text.trim();
  String? get _personTag => _personIdentifier.text.trim().isEmpty
      ? null
      : _personIdentifier.text.trim();
  String get _personSettingName =>
      _moneyPersonSettingName(_savedPersonName, _personTag);
  String get _personDisplayLabel =>
      _personTag == null ? _savedPersonName : '$_savedPersonName · $_personTag';

  String? _personNameError(String? value) {
    final required = requiredText(value);
    if (required != null) return required;
    if (_savedPersonName.length > 90) return 'Name is too long';
    return null;
  }

  String? _personTagError(String? value) {
    if (!_showPersonLabel) return null;
    if (value == null || value.trim().isEmpty) {
      return 'Add a label to distinguish this person';
    }
    if (value.contains('(') || value.contains(')')) {
      return 'Use a label without parentheses';
    }
    return null;
  }

  void _clearContactForPersonChange() {
    _phone.clear();
    _upiId.clear();
    _phoneLoaded = false;
    _upiLoaded = false;
  }

  Future<void> _loadPhoneFor(String name) async {
    final key = _personSettingName;
    final db = ref.read(databaseProvider);
    final legacyKey =
        widget.record != null && widget.record!.personTag == null && key != name
        ? name
        : null;
    final phone =
        await _savedMoneyPhone(db, key) ??
        (legacyKey == null ? null : await _savedMoneyPhone(db, legacyKey));
    final upiId =
        await _savedMoneyUpi(db, key) ??
        (legacyKey == null ? null : await _savedMoneyUpi(db, legacyKey));
    if (!mounted || _personSettingName != key) return;
    _phone.text = phone ?? '';
    _upiId.text = upiId ?? '';
    _phoneLoaded = true;
    _upiLoaded = true;
  }

  @override
  void dispose() {
    _person.dispose();
    _personIdentifier.dispose();
    _phone.dispose();
    _upiId.dispose();
    _amount.dispose();
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final methods = ref.watch(paymentMethodsProvider).valueOrNull ?? const [];
    if (widget.record == null &&
        _paymentMethodId == null &&
        methods.isNotEmpty) {
      _paymentMethodId = _methodIdForTile(_selectedPayment, methods);
    }
    if (widget.record != null && _paymentMethodId != null) {
      final current = methods.where((item) => item.id == _paymentMethodId);
      if (current.isNotEmpty) _selectedPayment = _tileForMethod(current.first);
    }
    final maxHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).bottom -
        24;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        key: const ValueKey('money-form-sheet'),
        constraints: BoxConstraints(
          maxHeight: maxHeight.clamp(240.0, MediaQuery.sizeOf(context).height),
        ),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 12, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.record == null
                                ? 'New Record'
                                : 'Edit Record',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _direction == MoneyDirection.given
                                ? 'Money given'
                                : 'Money borrowed',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: _moneyMuted(context)),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: AppTheme.homePaletteOf(context).surfaceAlt,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      for (var index = 0; index < 3; index++) ...[
                        if (index > 0) const SizedBox(width: 8),
                        Expanded(
                          child: InkWell(
                            onTap: () {
                              FocusScope.of(context).unfocus();
                              setState(() => _step = index);
                            },
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                              decoration: BoxDecoration(
                                color: index == _step
                                    ? AppTheme.homePaletteOf(context).surface
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                                border: index == _step
                                    ? Border.all(color: _moneyBorder(context))
                                    : null,
                              ),
                              child: Center(
                                child: Text(
                                  const [
                                    '01 · Details',
                                    '02 · Dates & contact',
                                    '03 · Review',
                                  ][index],
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  style: Theme.of(context).textTheme.labelSmall
                                      ?.copyWith(
                                        color: index == _step
                                            ? _moneyInk(context)
                                            : _moneyMuted(context),
                                        fontWeight: index == _step
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Flexible(
                fit: FlexFit.loose,
                child: <Widget>[
                  ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      SegmentedToggle<MoneyDirection>(
                        segments: const [
                          ButtonSegment(
                            value: MoneyDirection.given,
                            label: Text('I gave'),
                          ),
                          ButtonSegment(
                            value: MoneyDirection.borrowed,
                            label: Text('I borrowed'),
                          ),
                        ],
                        selected: {_direction},
                        filled: true,
                        selectedBackground: AppTheme.homePaletteOf(
                          context,
                        ).surfaceAlt,
                        selectedForeground: _moneyInk(context),
                        onSelectionChanged: widget.record == null
                            ? (value) =>
                                  setState(() => _direction = value.single)
                            : null,
                      ),
                      if (widget.record != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          'Direction is fixed for an existing record.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 24),
                      HeroAmountInput(
                        controller: _amount,
                        label: 'Amount',
                        validator: _moneyAmountText,
                        calculator: () =>
                            openCalculator(
                              context,
                              initial: _amount.text,
                              amountLabel: 'Amount',
                            ).then((value) {
                              if (value != null && mounted) {
                                setState(() => _amount.text = value);
                              }
                            }),
                      ),
                      const SizedBox(height: 24),
                      FilledField(
                        label: 'Person',
                        child: TextFormField(
                          controller: _person,
                          textCapitalization: TextCapitalization.words,
                          decoration: financeFieldDecoration(
                            context,
                            hint: 'Select or enter person',
                            icon: Icons.person_outline,
                          ),
                          validator: _personNameError,
                          onChanged: (_) {
                            _personChosenFromExisting = false;
                            _clearContactForPersonChange();
                          },
                          onFieldSubmitted: (_) =>
                              _loadPhoneFor(_personSettingName),
                        ),
                      ),
                      _RecentMoneyPeople(
                        selected: _person,
                        onSelected: (name) {
                          final parts = _splitMoneyPersonLabel(name);
                          setState(() {
                            _clearContactForPersonChange();
                            _person.text = parts.$1;
                            _personIdentifier.text = parts.$2;
                            _showPersonLabel = parts.$2.isNotEmpty;
                            _personChosenFromExisting = true;
                          });
                          _loadPhoneFor(name);
                        },
                      ),
                      if (!_showPersonLabel)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () =>
                                setState(() => _showPersonLabel = true),
                            icon: const Icon(
                              Icons.person_add_alt_1_outlined,
                              size: 18,
                            ),
                            label: const Text(
                              'Different person with same name?',
                            ),
                          ),
                        )
                      else ...[
                        const SizedBox(height: 12),
                        FilledField(
                          label: 'Person label',
                          child: TextFormField(
                            controller: _personIdentifier,
                            maxLength: 24,
                            textCapitalization: TextCapitalization.words,
                            validator: _personTagError,
                            onChanged: (_) {
                              _clearContactForPersonChange();
                              _loadPhoneFor(_personSettingName);
                            },
                            decoration: financeFieldDecoration(
                              context,
                              hint: 'e.g. Work or Family',
                              icon: Icons.badge_outlined,
                            ),
                          ),
                        ),
                        Text(
                          'Use a different label for each person sharing this name.',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: _moneyMuted(context)),
                        ),
                      ],
                    ],
                  ),
                  ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      const SizedBox(height: 12),
                      FilledField(
                        label: 'Phone number (optional)',
                        child: TextFormField(
                          controller: _phone,
                          keyboardType: TextInputType.phone,
                          decoration: financeFieldDecoration(
                            context,
                            hint: 'Country code and number',
                            icon: Icons.phone_outlined,
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return null;
                            }
                            return _whatsAppDigits(value).length < 11
                                ? 'Enter a valid phone number'
                                : null;
                          },
                        ),
                      ),
                      if (_direction == MoneyDirection.borrowed) ...[
                        const SizedBox(height: 12),
                        FilledField(
                          label: 'Payee UPI ID (optional)',
                          child: TextFormField(
                            controller: _upiId,
                            keyboardType: TextInputType.emailAddress,
                            autocorrect: false,
                            decoration: financeFieldDecoration(
                              context,
                              hint: 'name@bank',
                              icon: Icons.account_balance_wallet_outlined,
                            ),
                            validator: (value) =>
                                value == null || value.trim().isEmpty
                                ? null
                                : _upiIdError(value),
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final recordDate = DateTile(
                            label: 'Record date',
                            value: _date,
                            onChanged: (value) {
                              if (value != null) setState(() => _date = value);
                            },
                          );
                          final dueDate = DateTile(
                            label: 'Due date',
                            value: _due,
                            allowClear: true,
                            onChanged: (value) => setState(() => _due = value),
                          );
                          if (constraints.maxWidth < 480) {
                            return Column(
                              children: [
                                recordDate,
                                const SizedBox(height: 12),
                                dueDate,
                              ],
                            );
                          }
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: recordDate),
                              const SizedBox(width: 12),
                              Expanded(child: dueDate),
                            ],
                          );
                        },
                      ),
                      if (DateUtils.dateOnly(
                        _date,
                      ).isAfter(DateUtils.dateOnly(DateTime.now()))) ...[
                        const SizedBox(height: 6),
                        Text(
                          'This date is in the future',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                fontSize: 13,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final chip in const [
                            'Today',
                            '+7 days',
                            '+30 days',
                            'Custom',
                            'None',
                          ])
                            ActionChip(
                              label: Text(chip),
                              onPressed: () async {
                                if (chip == 'None') {
                                  setState(() => _due = null);
                                  return;
                                }
                                if (chip == 'Custom') {
                                  final picked = await pickAppDate(
                                    context,
                                    _due ?? DateTime.now(),
                                  );
                                  if (mounted && picked != null) {
                                    setState(() => _due = picked);
                                  }
                                  return;
                                }
                                final today = DateTime.now();
                                final offset = chip == 'Today'
                                    ? 0
                                    : chip == '+7 days'
                                    ? 7
                                    : 30;
                                setState(
                                  () => _due = DateTime(
                                    today.year,
                                    today.month,
                                    today.day + offset,
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                  ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      Text(
                        'Check before saving',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: _moneyInk(context),
                            ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${_direction == MoneyDirection.given ? 'Money lent to' : 'Money borrowed from'} ${_person.text.trim().isEmpty ? 'a person' : displayName(_personDisplayLabel)}',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: _moneyMuted(context),
                        ),
                      ),
                      const SizedBox(height: 20),
                      const FinanceFieldLabel('Payment method'),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          for (final entry in const [
                            ('CASH', Icons.payments_outlined),
                            ('UPI', Icons.qr_code_2),
                            ('CARD', Icons.credit_card_outlined),
                            ('TRANSFER', Icons.account_balance_outlined),
                          ])
                            Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  right: entry.$1 == 'TRANSFER' ? 0 : 8,
                                ),
                                child: OptionTile(
                                  label: entry.$1,
                                  icon: entry.$2,
                                  selected: _selectedPayment == entry.$1,
                                  onTap: () => setState(() {
                                    _selectedPayment = entry.$1;
                                    _paymentMethodId = _methodIdForTile(
                                      entry.$1,
                                      methods,
                                    );
                                  }),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      FilledField(
                        label: 'Notes',
                        child: TextFormField(
                          controller: _notes,
                          decoration: financeFieldDecoration(
                            context,
                            hint: 'Optional notes',
                          ),
                          minLines: 2,
                          maxLines: 4,
                        ),
                      ),
                    ],
                  ),
                ][_step],
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                child: Row(
                  children: [
                    if (_step > 0) ...[
                      TextButton(
                        onPressed: () => setState(() => _step--),
                        child: const Text('Back'),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          shape: const StadiumBorder(),
                          minimumSize: const Size.fromHeight(54),
                          backgroundColor: _moneyInk(context),
                          foregroundColor: AppTheme.homePaletteOf(context).bg,
                        ),
                        onPressed: _submitting
                            ? null
                            : widget.record != null || _step == 2
                            ? _save
                            : _nextStep,
                        icon: Icon(
                          widget.record != null || _step == 2
                              ? Icons.save_outlined
                              : Icons.arrow_forward,
                        ),
                        label: Text(
                          widget.record != null
                              ? 'Save changes'
                              : _step == 2
                              ? 'Save record'
                              : 'Continue',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _nextStep() {
    if (_step == 0) {
      if (_personNameError(_person.text) != null ||
          _personTagError(_personIdentifier.text) != null ||
          _moneyAmountText(_amount.text) != null) {
        _formKey.currentState?.validate();
        return;
      }
    } else if (_step == 1) {
      if (_phone.text.trim().isNotEmpty &&
          _whatsAppDigits(_phone.text).length < 11) {
        _formKey.currentState?.validate();
        return;
      }
      if (_direction == MoneyDirection.borrowed &&
          _upiId.text.trim().isNotEmpty &&
          _upiIdError(_upiId.text) != null) {
        _formKey.currentState?.validate();
        return;
      }
    }
    FocusScope.of(context).unfocus();
    setState(() => _step++);
  }

  String _tileForMethod(PaymentMethod method) {
    final text = '${method.label} ${method.kind}'.toLowerCase();
    if (text.contains('cash')) return 'CASH';
    if (text.contains('upi')) return 'UPI';
    if (text.contains('card')) return 'CARD';
    return 'TRANSFER';
  }

  int? _methodIdForTile(String tile, List<PaymentMethod> methods) {
    final matches = methods.where((method) => _tileForMethod(method) == tile);
    return matches.isEmpty ? null : matches.first.id;
  }

  Future<void> _save() async {
    if (_submitting || _checkingIdentity) return;
    if (_personNameError(_person.text) != null ||
        _personTagError(_personIdentifier.text) != null ||
        _moneyAmountText(_amount.text) != null) {
      setState(() => _step = 0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _formKey.currentState?.validate();
      });
      return;
    }
    if ((_phone.text.trim().isNotEmpty &&
            _whatsAppDigits(_phone.text).length < 11) ||
        (_direction == MoneyDirection.borrowed &&
            _upiId.text.trim().isNotEmpty &&
            _upiIdError(_upiId.text) != null)) {
      setState(() => _step = 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _formKey.currentState?.validate();
      });
      return;
    }
    if (!_formKey.currentState!.validate()) return;
    if (widget.record == null &&
        _personTag == null &&
        !_personChosenFromExisting) {
      _checkingIdentity = true;
      try {
        final db = ref.read(databaseProvider);
        final existing = await db.select(db.moneyRecords).get();
        if (!mounted) return;
        final wouldMerge = existing.any(
          (record) =>
              record.direction == _direction &&
              record.personTag == null &&
              record.personName.trim().toLowerCase() ==
                  _savedPersonName.toLowerCase(),
        );
        if (wouldMerge) {
          final samePerson = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Same person?'),
              content: Text(
                'A record for ${displayName(_savedPersonName)} already exists. '
                'Are these records for the same person?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Different person'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Same person'),
                ),
              ],
            ),
          );
          if (!mounted || samePerson == null) return;
          if (!samePerson) {
            setState(() {
              _step = 0;
              _showPersonLabel = true;
            });
            return;
          }
          _personChosenFromExisting = true;
        }
      } finally {
        _checkingIdentity = false;
      }
    }
    try {
      final item = MoneyRecordsCompanion(
        id: widget.record == null
            ? const Value.absent()
            : Value(widget.record!.id),
        personName: Value(_savedPersonName),
        personTag: Value(_personTag),
        direction: Value(_direction),
        amountPaise: Value(parseRupeesToPaise(_amount.text)),
        recordDate: Value(_date),
        dueDate: Value(_due),
        paymentMethodId: Value(_paymentMethodId),
        status: Value(widget.record?.status ?? MoneyStatus.active),
        notes: Value(_notes.text.trim().isEmpty ? null : _notes.text.trim()),
        updatedAt: Value(DateTime.now()),
      );
      final repo = ref.read(financeRepositoryProvider);
      final db = ref.read(databaseProvider);
      final personName = _personSettingName;
      final phone = _phone.text.trim();
      final upiId = _upiId.text.trim();
      setState(() => _submitting = true);
      closeFinanceSheetAndSave(context, () async {
        await repo.saveMoneyRecord(item);
        if (phone.isEmpty && _phoneLoaded && widget.record != null) {
          await (db.delete(db.settings)..where(
                (setting) => setting.key.equals(_moneyPhoneKey(personName)),
              ))
              .go();
        } else if (phone.isNotEmpty) {
          await db
              .into(db.settings)
              .insertOnConflictUpdate(
                SettingsCompanion.insert(
                  key: _moneyPhoneKey(personName),
                  value: phone,
                ),
              );
        }
        if (_direction == MoneyDirection.borrowed) {
          if (upiId.isEmpty && _upiLoaded && widget.record != null) {
            await (db.delete(db.settings)..where(
                  (setting) => setting.key.equals(_moneyUpiKey(personName)),
                ))
                .go();
          } else if (upiId.isNotEmpty) {
            await db
                .into(db.settings)
                .insertOnConflictUpdate(
                  SettingsCompanion.insert(
                    key: _moneyUpiKey(personName),
                    value: upiId,
                  ),
                );
          }
        }
      }, errorMessage: 'Could not save this money record.');
    } on FormatException catch (error) {
      if (mounted) setState(() => _submitting = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message.toString())));
    }
  }
}

class _RecentMoneyPeople extends ConsumerStatefulWidget {
  const _RecentMoneyPeople({required this.selected, required this.onSelected});

  final TextEditingController selected;
  final ValueChanged<String> onSelected;

  @override
  ConsumerState<_RecentMoneyPeople> createState() => _RecentMoneyPeopleState();
}

class _RecentMoneyPeopleState extends ConsumerState<_RecentMoneyPeople> {
  Animation<double>? _routeAnimation;
  bool _ready = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (_routeAnimation != animation) {
      _routeAnimation?.removeStatusListener(_onAnimationStatus);
      _routeAnimation = animation;
      animation?.addStatusListener(_onAnimationStatus);
    }
    if (animation == null || animation.status == AnimationStatus.completed) {
      _ready = true;
    }
  }

  void _onAnimationStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || _ready) return;
    _routeAnimation?.removeStatusListener(_onAnimationStatus);
    setState(() => _ready = true);
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_onAnimationStatus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.shrink();
    final records =
        ref.watch(moneyRecordsProvider).valueOrNull ??
        const <MoneyRecordDetail>[];
    final recent = [...records]
      ..sort((a, b) => b.record.updatedAt.compareTo(a.record.updatedAt));
    final people = recent
        .map(
          (item) => item.record.personTag?.trim().isNotEmpty == true
              ? '${item.record.personName.trim()} (${item.record.personTag!.trim()})'
              : item.record.personName.trim(),
        )
        .where((name) => name.isNotEmpty)
        .toSet()
        .take(6)
        .toList();
    if (people.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: ChipSelector(
        options: people,
        selected: widget.selected.text,
        onSelected: widget.onSelected,
      ),
    );
  }
}

class RepaymentSheet extends ConsumerStatefulWidget {
  const RepaymentSheet({
    super.key,
    required this.recordId,
    required this.remainingPaise,
  });

  final int recordId;
  final int remainingPaise;

  @override
  ConsumerState<RepaymentSheet> createState() => _RepaymentSheetState();
}

class _RepaymentSheetState extends ConsumerState<RepaymentSheet> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _notes = TextEditingController();
  bool _submitting = false;
  DateTime _paidOn = DateTime.now();
  String _quickAmount = 'Custom';
  String _quickDate = 'Today';

  String? _validateRepaymentAmount(String? value) {
    final base = _moneyAmountText(value);
    if (base != null) return base;
    final amount = parseRupeesToPaise(value!);
    if (amount > widget.remainingPaise) {
      return 'Repayment cannot be greater than the remaining balance of ${formatMoney(widget.remainingPaise)}.';
    }
    return null;
  }

  @override
  void dispose() {
    _amount.dispose();
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final availableHeight =
        screenHeight -
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.paddingOf(context).top -
        MediaQuery.paddingOf(context).bottom -
        24;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: availableHeight.clamp(0.0, screenHeight * .78),
        ),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Add repayment',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            'Remaining ${formatMoney(widget.remainingPaise)}',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: AppTheme.colorsOf(
                                    context,
                                  ).secondaryText,
                                ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Flexible(
                fit: FlexFit.loose,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HeroAmountInput(
                        controller: _amount,
                        label: 'REPAYMENT AMOUNT',
                        validator: _validateRepaymentAmount,
                        onChanged: (_) {
                          if (_quickAmount != 'Custom') {
                            setState(() => _quickAmount = 'Custom');
                          }
                          _formKey.currentState?.validate();
                        },
                        calculator: () async {
                          final value = await openCalculator(
                            context,
                            initial: _amount.text,
                            amountLabel: 'Repayment amount',
                          );
                          if (value != null && mounted) {
                            _amount.text = value;
                            setState(() => _quickAmount = 'Custom');
                            _formKey.currentState?.validate();
                          }
                        },
                      ),
                      const SizedBox(height: 10),
                      ChipSelector(
                        options: [
                          'Full ${formatMoney(widget.remainingPaise)}',
                          'Half ${formatMoney(widget.remainingPaise ~/ 2)}',
                          'Custom',
                        ],
                        selected: _quickAmount,
                        onSelected: (choice) {
                          setState(() => _quickAmount = choice);
                          if (choice.startsWith('Full')) {
                            _amount.text = rupeesText(widget.remainingPaise);
                          }
                          if (choice.startsWith('Half')) {
                            _amount.text = rupeesText(
                              widget.remainingPaise ~/ 2,
                            );
                          }
                          _formKey.currentState?.validate();
                        },
                      ),
                      const SizedBox(height: 16),
                      const FinanceFieldLabel('DATE'),
                      const SizedBox(height: 8),
                      ChipSelector(
                        options: const ['Today', 'Yesterday', 'Pick date'],
                        selected: _quickDate,
                        onSelected: (choice) async {
                          if (choice == 'Pick date') {
                            final picked = await pickAppDate(context, _paidOn);
                            if (picked != null && mounted) {
                              setState(() {
                                _paidOn = picked;
                                _quickDate = choice;
                              });
                            }
                            return;
                          }
                          final now = DateTime.now();
                          setState(() {
                            _paidOn = DateTime(
                              now.year,
                              now.month,
                              now.day - (choice == 'Yesterday' ? 1 : 0),
                            );
                            _quickDate = choice;
                          });
                        },
                      ),
                      if (_quickDate == 'Pick date') ...[
                        const SizedBox(height: 6),
                        Text(
                          formatDate(_paidOn),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledField(
                        label: 'NOTE (OPTIONAL)',
                        child: TextFormField(
                          controller: _notes,
                          decoration: financeFieldDecoration(
                            context,
                            hint: 'Add a note',
                          ),
                          maxLines: 2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      ChipSelector(
                        options: const ['Cash', 'UPI', 'Bank transfer'],
                        selected: _notes.text,
                        onSelected: (choice) =>
                            setState(() => _notes.text = choice),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      shape: const StadiumBorder(),
                      minimumSize: const Size.fromHeight(54),
                    ),
                    onPressed: _submitting ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Save'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _save() {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);
    final amount = parseRupeesToPaise(_amount.text);
    final notes = _notes.text.trim();
    final repo = ref.read(financeRepositoryProvider);
    closeFinanceSheetAndSave(
      context,
      () => repo.addRepayment(
        widget.recordId,
        amount,
        notes.isEmpty ? null : notes,
        _paidOn,
      ),
      errorMessage: 'Could not save this repayment.',
    );
  }
}
