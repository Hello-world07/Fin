import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:personal_finance/src/core/app_theme.dart';
import 'package:personal_finance/src/core/providers.dart';
import 'package:personal_finance/src/data/database.dart';
import 'package:personal_finance/src/data/repositories.dart';
import 'package:personal_finance/src/domain/enums.dart';
import 'package:personal_finance/src/features/subscriptions/subscriptions_screen.dart';

void main() {
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('Bills views fit 360dp and separate statuses in $mode', (
      tester,
    ) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = FinanceRepository(db);
      final due = DateTime.now().add(const Duration(days: 3));
      for (final (name, status) in [
        ('Wifi', SubscriptionStatus.active),
        ('Gym', SubscriptionStatus.paused),
      ]) {
        await repo.saveSubscription(
          SubscriptionsCompanion.insert(
            name: name,
            amountPaise: 49900,
            frequency: PaymentFrequency.monthly,
            nextBillingDate: due,
            status: status,
          ),
        );
      }
      await tester.binding.setSurfaceSize(const Size(360, 800));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            financeRepositoryProvider.overrideWithValue(repo),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: mode,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: const SubscriptionsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Bills'), findsOneWidget);
      expect(find.text('Wifi'), findsOneWidget);
      await tester.tap(find.text('Active').first);
      await tester.pumpAndSettle();
      expect(find.text('Wifi'), findsOneWidget);
      await tester.tap(find.text('Paused').first);
      await tester.pumpAndSettle();
      expect(find.text('Gym'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  }
}
