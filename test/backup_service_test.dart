import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:personal_finance/src/data/backup_service.dart';
import 'package:personal_finance/src/data/backup_codec.dart';
import 'package:personal_finance/src/data/database.dart';
import 'package:personal_finance/src/data/repositories.dart';
import 'package:personal_finance/src/domain/enums.dart';

void main() {
  late AppDatabase db;
  late FinanceRepository repo;
  late LocalBackupService backup;

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    repo = FinanceRepository(db);
    backup = LocalBackupService(db);
  });

  tearDown(() => db.close());

  test('round trips all finance tables and preserves history', () async {
    final emiId = await repo.saveEmi(
      EmisCompanion.insert(
        name: 'Phone',
        principalPaise: 1000000,
        emiAmountPaise: 500000,
        tenureMonths: 2,
        startDate: DateTime(2026, 10, 1),
        nextDueDate: DateTime(2026, 10, 1),
        frequency: PaymentFrequency.monthly,
        status: EmiStatus.active,
      ),
    );
    final emi = await repo.emiDetail(emiId);
    await repo.markEmiPaid(
      emiId,
      expectedDueDate: emi.nextUnpaidInstallment!.dueDate,
      expectedInstallmentNumber: 1,
      paidEarly: true,
    );
    final moneyId = await repo.saveMoneyRecord(
      MoneyRecordsCompanion.insert(
        personName: 'Ravi',
        direction: MoneyDirection.given,
        amountPaise: 300000,
        recordDate: DateTime(2026, 10, 1),
        status: MoneyStatus.active,
      ),
    );
    await repo.addRepayment(
      moneyId,
      100000,
      'Part payment',
      DateTime(2026, 10, 2),
    );
    await repo.saveSubscription(
      SubscriptionsCompanion.insert(
        name: 'Music',
        amountPaise: 99900,
        frequency: PaymentFrequency.monthly,
        nextBillingDate: DateTime(2026, 11, 1),
        status: SubscriptionStatus.active,
      ),
    );
    await db
        .into(db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(key: 'appearance.themeMode', value: 'dark'),
        );
    await db
        .into(db.settings)
        .insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: 'privacy.appLock.enabled',
            value: 'true',
          ),
        );

    final json = await backup.createBackupJson();
    await repo.clearAllData();
    await backup.restoreJson(json);

    expect((await repo.emiDetail(emiId)).payments.single.paidEarly, isTrue);
    expect(
      (await repo.moneyDetail(moneyId)).repayments.single.amountPaise,
      100000,
    );
    expect((await db.select(db.subscriptions).get()).single.name, 'Music');
    expect((await repo.watchActivity().first), hasLength(greaterThan(0)));
    final settings = await db.select(db.settings).get();
    expect(
      settings.singleWhere((item) => item.key == 'appearance.themeMode').value,
      'dark',
    );
    expect(
      settings
          .singleWhere((item) => item.key == 'privacy.appLock.enabled')
          .value,
      'true',
    );
  });

  test('rejects invalid backup before replacing stored records', () async {
    await repo.saveSubscription(
      SubscriptionsCompanion.insert(
        name: 'Keep me',
        amountPaise: 50000,
        frequency: PaymentFrequency.monthly,
        nextBillingDate: DateTime(2026, 11, 1),
        status: SubscriptionStatus.active,
      ),
    );

    await expectLater(
      backup.restoreJson('{"format":"wrong"}'),
      throwsFormatException,
    );
    expect((await db.select(db.subscriptions).get()).single.name, 'Keep me');
  });

  test('accepts a version 5 backup with unchanged table columns', () async {
    final current = await backup.inspectBytes(await backup.createBackupBytes());
    final legacy = BackupDocument(
      tables: current.tables,
      counts: current.counts,
      createdAt: current.createdAt,
      appVersion: current.appVersion,
      schemaVersion: 5,
      encrypted: current.encrypted,
      legacy: current.legacy,
      dataChecksum: current.dataChecksum,
    );
    final columns = await backup.validateDocument(legacy);
    expect(columns['emis'], contains('type'));
  });

  test(
    'restores schema 8 money records without the later person tag field',
    () async {
      final moneyId = await repo.saveMoneyRecord(
        MoneyRecordsCompanion.insert(
          personName: 'Sample person',
          direction: MoneyDirection.borrowed,
          amountPaise: 240000,
          recordDate: DateTime(2026, 10, 4),
          status: MoneyStatus.active,
          notes: const Value('Sample note'),
        ),
      );
      await repo.addRepayment(
        moneyId,
        40000,
        'Sample repayment',
        DateTime(2026, 10, 5),
      );
      final current = await backup.inspectBytes(
        await backup.createBackupBytes(),
      );
      final tables =
          jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
      final oldMoneyRecord =
          (tables['money_records'] as List).single as Map<String, dynamic>;
      oldMoneyRecord.remove('person_tag');
      final legacy = await backup.inspectBytes(
        await BackupCodec.encode(
          tables: tables,
          schemaVersion: 8,
          appVersion: current.appVersion,
          createdAt: current.createdAt,
        ),
      );

      await backup.restoreDocument(legacy);

      final restored = await repo.moneyDetail(moneyId);
      expect(restored.record.personName, 'Sample person');
      expect(restored.record.direction, MoneyDirection.borrowed);
      expect(restored.record.amountPaise, 240000);
      expect(restored.record.personTag, isNull);
      expect(restored.record.notes, 'Sample note');
      expect(restored.repayments.single.amountPaise, 40000);
    },
  );

  test(
    'reports missing backup fields by row without showing row values',
    () async {
      final moneyId = await repo.saveMoneyRecord(
        MoneyRecordsCompanion.insert(
          personName: 'Private sample value',
          direction: MoneyDirection.given,
          amountPaise: 10000,
          recordDate: DateTime(2026, 10, 4),
          status: MoneyStatus.active,
        ),
      );
      expect(moneyId, greaterThan(0));
      final current = await backup.inspectBytes(
        await backup.createBackupBytes(),
      );
      final tables =
          jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
      ((tables['money_records'] as List).single as Map<String, dynamic>).remove(
        'person_tag',
      );
      final malformed = BackupDocument(
        tables: tables,
        counts: current.counts,
        createdAt: current.createdAt,
        appVersion: current.appVersion,
        schemaVersion: 9,
        encrypted: current.encrypted,
        legacy: current.legacy,
        dataChecksum: current.dataChecksum,
      );

      await expectLater(
        backup.validateDocument(malformed),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Invalid row 1 in money_records (missing fields: person_tag).',
          ),
        ),
      );
    },
  );

  test('rolls back database changes when row insertion fails', () async {
    await repo.saveSubscription(
      SubscriptionsCompanion.insert(
        name: 'Keep me',
        amountPaise: 50000,
        frequency: PaymentFrequency.monthly,
        nextBillingDate: DateTime(2026, 11, 1),
        status: SubscriptionStatus.active,
      ),
    );
    final current = await backup.inspectBytes(await backup.createBackupBytes());
    final tables =
        jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
    tables['subscriptions'] = <dynamic>[];
    tables['settings'] = <dynamic>[
      {'key': 'duplicate', 'value': 'one'},
      {'key': 'duplicate', 'value': 'two'},
    ];
    final invalid = BackupDocument(
      tables: tables,
      counts: current.counts,
      createdAt: current.createdAt,
      appVersion: current.appVersion,
      schemaVersion: current.schemaVersion,
      encrypted: current.encrypted,
      legacy: current.legacy,
      dataChecksum: current.dataChecksum,
    );

    await expectLater(
      backup.restoreDocument(invalid),
      throwsA(isA<Exception>()),
    );
    expect((await db.select(db.subscriptions).get()).single.name, 'Keep me');
  });

  test('restores old EMI backups with default financing terms', () async {
    await repo.saveEmi(
      EmisCompanion.insert(
        name: 'Existing loan',
        principalPaise: 1200000,
        emiAmountPaise: 100000,
        tenureMonths: 12,
        startDate: DateTime(2026, 11, 1),
        nextDueDate: DateTime(2026, 11, 1),
        frequency: PaymentFrequency.monthly,
        status: EmiStatus.active,
      ),
    );
    final current = await backup.inspectBytes(await backup.createBackupBytes());
    final tables =
        jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
    final oldEmi = (tables['emis'] as List).single as Map<String, dynamic>;
    for (final column in [
      'interest_method',
      'interest_period',
      'product_price_paise',
      'down_payment_paise',
      'fees_paise',
      'contractual_emi',
    ]) {
      oldEmi.remove(column);
    }
    final legacy = BackupDocument(
      tables: tables,
      counts: current.counts,
      createdAt: current.createdAt,
      appVersion: current.appVersion,
      schemaVersion: 6,
      encrypted: current.encrypted,
      legacy: current.legacy,
      dataChecksum: current.dataChecksum,
    );
    await backup.validateDocument(legacy);
    expect(oldEmi['interest_method'], 'reducing');
    expect(oldEmi['interest_period'], 'annual');
    expect(oldEmi['fees_paise'], 0);
  });

  test(
    'restores legacy given and personal EMIs with money and bills',
    () async {
      final personalId = await repo.saveEmi(
        EmisCompanion.insert(
          name: 'Personal loan',
          principalPaise: 240000,
          emiAmountPaise: 120000,
          tenureMonths: 2,
          startDate: DateTime(2026, 10, 1),
          nextDueDate: DateTime(2026, 10, 1),
          frequency: PaymentFrequency.monthly,
          status: EmiStatus.active,
        ),
      );
      final givenId = await repo.saveEmi(
        EmisCompanion.insert(
          name: 'Given to another person',
          type: const Value('Friend repayment:Loan'),
          principalPaise: 180000,
          emiAmountPaise: 90000,
          tenureMonths: 2,
          startDate: DateTime(2026, 10, 3),
          nextDueDate: DateTime(2026, 10, 3),
          frequency: PaymentFrequency.monthly,
          status: EmiStatus.active,
        ),
      );
      final moneyId = await repo.saveMoneyRecord(
        MoneyRecordsCompanion.insert(
          personName: 'Borrowed from friend',
          direction: MoneyDirection.borrowed,
          amountPaise: 50000,
          recordDate: DateTime(2026, 10, 4),
          status: MoneyStatus.active,
          notes: const Value('Keep original terms'),
        ),
      );
      await repo.saveSubscription(
        SubscriptionsCompanion.insert(
          name: 'Annual service',
          amountPaise: 36000,
          frequency: PaymentFrequency.yearly,
          nextBillingDate: DateTime(2027, 10, 5),
          status: SubscriptionStatus.active,
        ),
      );
      final current = await backup.inspectBytes(
        await backup.createBackupBytes(),
      );
      final tables =
          jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
      for (final row
          in (tables['money_records'] as List).cast<Map<String, dynamic>>()) {
        row.remove('person_tag');
      }
      final legacy = await backup.inspectBytes(
        await BackupCodec.encode(
          tables: tables,
          schemaVersion: 8,
          appVersion: current.appVersion,
          createdAt: current.createdAt,
        ),
      );

      await repo.clearAllData();
      await backup.restoreDocument(legacy);

      expect((await repo.emiDetail(personalId)).emi.principalPaise, 240000);
      expect((await repo.emiDetail(givenId)).emi.type, 'Friend repayment:Loan');
      expect(
        (await repo.moneyDetail(moneyId)).record.notes,
        'Keep original terms',
      );
      expect(
        (await db.select(db.subscriptions).get()).single.amountPaise,
        36000,
      );
    },
  );

  test(
    'invalid EMI type names its field and keeps the database intact',
    () async {
      await repo.saveEmi(
        EmisCompanion.insert(
          name: 'Private loan name',
          principalPaise: 240000,
          emiAmountPaise: 120000,
          tenureMonths: 2,
          startDate: DateTime(2026, 10, 1),
          nextDueDate: DateTime(2026, 10, 1),
          frequency: PaymentFrequency.monthly,
          status: EmiStatus.active,
        ),
      );
      final current = await backup.inspectBytes(
        await backup.createBackupBytes(),
      );
      final tables =
          jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
      ((tables['emis'] as List).single as Map<String, dynamic>)['type'] =
          'Friend repayment:Unknown';
      final invalid = BackupDocument(
        tables: tables,
        counts: current.counts,
        createdAt: current.createdAt,
        appVersion: current.appVersion,
        schemaVersion: current.schemaVersion,
        encrypted: current.encrypted,
        legacy: current.legacy,
        dataChecksum: current.dataChecksum,
      );

      await expectLater(
        backup.restoreDocument(invalid),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Invalid emis row 1, field type (unknown value).',
          ),
        ),
      );
      expect((await db.select(db.emis).get()).single.name, 'Private loan name');
    },
  );

  test('partial EMI payments can share one installment', () async {
    final emiId = await repo.saveEmi(
      EmisCompanion.insert(
        name: 'Partial payment sample',
        principalPaise: 200000,
        emiAmountPaise: 100000,
        tenureMonths: 2,
        startDate: DateTime(2026, 10, 1),
        nextDueDate: DateTime(2026, 10, 1),
        frequency: PaymentFrequency.monthly,
        status: EmiStatus.active,
      ),
    );
    final first = (await repo.emiDetail(emiId)).nextUnpaidInstallment!;
    for (final amount in [40000, 60000]) {
      expect(
        await repo.recordEmiPayment(
          emiId,
          expectedDueDate: first.dueDate,
          expectedInstallmentNumber: first.number,
          amountPaise: amount,
        ),
        isTrue,
      );
    }
    final document = await backup.inspectBytes(
      await backup.createBackupBytes(),
    );
    await backup.restoreDocument(document);
    final restored = await repo.emiDetail(emiId);
    expect(restored.payments, hasLength(2));
    expect(restored.paidByInstallment[1], 100000);
  });

  test(
    'overpaid partial installment is rejected without changing data',
    () async {
      final emiId = await repo.saveEmi(
        EmisCompanion.insert(
          name: 'Keep this EMI',
          principalPaise: 200000,
          emiAmountPaise: 100000,
          tenureMonths: 2,
          startDate: DateTime(2026, 10, 1),
          nextDueDate: DateTime(2026, 10, 1),
          frequency: PaymentFrequency.monthly,
          status: EmiStatus.active,
        ),
      );
      final current = await backup.inspectBytes(
        await backup.createBackupBytes(),
      );
      final tables =
          jsonDecode(jsonEncode(current.tables)) as Map<String, dynamic>;
      final payments = tables['emi_payments'] as List<dynamic>;
      payments.add({
        'id': 1,
        'emi_id': emiId,
        'amount_paise': 100001,
        'paid_on': 1790812800,
        'installment_number': 1,
        'paid_early': 0,
        'notes': null,
      });
      final invalid = BackupDocument(
        tables: tables,
        counts: current.counts,
        createdAt: current.createdAt,
        appVersion: current.appVersion,
        schemaVersion: current.schemaVersion,
        encrypted: current.encrypted,
        legacy: current.legacy,
        dataChecksum: current.dataChecksum,
      );
      await expectLater(
        backup.restoreDocument(invalid),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Invalid emi_payments row 1, field amount_paise (payments exceed the installment).',
          ),
        ),
      );
      expect((await db.select(db.emis).get()).single.name, 'Keep this EMI');
      expect(await db.select(db.emiPayments).get(), isEmpty);
    },
  );

  test(
    'real backup restores every finance row without changing the source',
    () async {
      final path = Platform.environment['FINKEEP_BACKUP_SAMPLE']!;
      final source = File(path);
      final originalBytes = await source.readAsBytes();
      final document = await backup.inspectBytes(originalBytes);
      await backup.restoreDocument(document);
      for (final table in const [
        'payment_methods',
        'emis',
        'emi_payments',
        'money_records',
        'money_repayments',
        'subscriptions',
        'settings',
        'activity_logs',
        'credit_cards',
        'card_statements',
        'card_ledger_entries',
        'card_emi_conversions',
        'card_conversion_payments',
      ]) {
        final orderColumn = table == 'settings' ? 'key' : 'id';
        final expected =
            (document.tables[table] as List)
                .cast<Map<String, dynamic>>()
                .map((row) => Map<String, dynamic>.from(row))
                .toList()
              ..sort(
                (a, b) =>
                    (a[orderColumn] as Comparable).compareTo(b[orderColumn]),
              );
        final actual =
            (await db
                    .customSelect('SELECT * FROM $table ORDER BY $orderColumn')
                    .get())
                .map((row) => row.data)
                .toList();
        expect(actual.length, expected.length, reason: '$table row count');
        for (var index = 0; index < expected.length; index++) {
          expect(
            actual[index].keys.toSet(),
            expected[index].keys.toSet(),
            reason: '$table row ${index + 1} field set',
          );
          for (final field in expected[index].keys) {
            expect(
              actual[index][field] == expected[index][field],
              isTrue,
              reason: '$table row ${index + 1} field $field differs',
            );
          }
        }
      }
      expect(await source.readAsBytes(), originalBytes);
    },
    skip: Platform.environment['FINKEEP_BACKUP_SAMPLE'] == null,
  );

  test('rejects invalid enum values before replacing data', () async {
    await repo.saveSubscription(
      SubscriptionsCompanion.insert(
        name: 'Keep me',
        amountPaise: 50000,
        frequency: PaymentFrequency.monthly,
        nextBillingDate: DateTime(2026, 11, 1),
        status: SubscriptionStatus.active,
      ),
    );
    final backupData =
        jsonDecode(await backup.createBackupJson()) as Map<String, dynamic>;
    final tables = backupData['tables'] as Map<String, dynamic>;
    final subscriptions = tables['subscriptions'] as List<dynamic>;
    (subscriptions.single as Map<String, dynamic>)['status'] = 'not-a-status';

    await expectLater(
      backup.restoreJson(jsonEncode(backupData)),
      throwsFormatException,
    );
    expect((await db.select(db.subscriptions).get()).single.name, 'Keep me');
  });
}
