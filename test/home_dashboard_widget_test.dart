import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:personal_finance/src/core/app_theme.dart';
import 'package:personal_finance/src/core/providers.dart';
import 'package:personal_finance/src/data/backup_service.dart';
import 'package:personal_finance/src/data/database.dart';
import 'package:personal_finance/src/data/repositories.dart';
import 'package:personal_finance/src/domain/enums.dart';
import 'package:personal_finance/src/features/dashboard/dashboard_screen.dart';

void main() {
  testWidgets('empty Home keeps the original starter state', (tester) async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(360, 800));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          financeRepositoryProvider.overrideWithValue(FinanceRepository(db)),
          backupStatusProvider.overrideWith(
            (ref) async => const BackupStatus(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const DashboardScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Net owed to you'), findsOneWidget);
    expect(find.text('Add an EMI'), findsOneWidget);
    expect(find.text('Start tracking'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    for (final width in [360.0, 430.0]) {
      testWidgets('Home cards fit ${width.toInt()}dp at 130% in $mode', (
        tester,
      ) async {
        final db = AppDatabase.test(NativeDatabase.memory());
        final repo = FinanceRepository(db);
        addTearDown(db.close);
        final due = DateTime.now().add(const Duration(days: 1));
        for (final (name, type) in [
          ('Bank', 'Loan'),
          ('Ravi', friendRepaymentType),
        ]) {
          await repo.saveEmi(
            EmisCompanion.insert(
              name: name,
              principalPaise: 200000,
              emiAmountPaise: 100000,
              tenureMonths: 2,
              startDate: due,
              nextDueDate: due,
              frequency: PaymentFrequency.monthly,
              status: EmiStatus.active,
              type: Value(type),
            ),
          );
        }
        final overdue = DateTime.now().subtract(const Duration(days: 10));
        await repo.saveEmi(
          EmisCompanion.insert(
            name: 'Overdue friend',
            principalPaise: 50000,
            emiAmountPaise: 50000,
            tenureMonths: 1,
            startDate: overdue,
            nextDueDate: overdue,
            frequency: PaymentFrequency.monthly,
            status: EmiStatus.active,
            type: const Value(friendRepaymentType),
          ),
        );
        await repo.saveMoneyRecord(
          MoneyRecordsCompanion.insert(
            personName: 'Jeevan',
            direction: MoneyDirection.given,
            amountPaise: 120000,
            recordDate: DateTime.now(),
            dueDate: Value(DateTime.now().add(const Duration(days: 3))),
            status: MoneyStatus.active,
          ),
        );
        await tester.binding.setSurfaceSize(Size(width, 800));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              databaseProvider.overrideWithValue(db),
              financeRepositoryProvider.overrideWithValue(repo),
              backupStatusProvider.overrideWith(
                (ref) async => const BackupStatus(),
              ),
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
              home: const DashboardScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final homeContext = tester.element(find.text('Fynara'));
        final palette = AppTheme.homePaletteOf(homeContext);
        expect(
          palette.brand,
          mode == ThemeMode.dark
              ? const Color(0xFF8DB0FF)
              : const Color(0xFF2F5BEA),
        );
        expect(
          palette.bg,
          mode == ThemeMode.dark
              ? const Color(0xFF0B1220)
              : const Color(0xFFF3F5F9),
        );
        expect(find.text('Personal EMI debt'), findsOneWidget);
        final scrollable = find.byType(Scrollable).first;
        expect(find.text('Given-to-others EMI'), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const ValueKey('home-personal-summary'))),
          tester.getSize(
            find.byKey(const ValueKey('home-givenToFriends-summary')),
          ),
        );
        expect(find.text('Overdue to receive'), findsNothing);
        expect(find.byTooltip('Next card'), findsNothing);
        expect(find.byTooltip('Previous card'), findsNothing);
        expect(find.text('Swipe cards'), findsNothing);
        expect(find.byKey(const ValueKey('home-card-deck-size')), findsNothing);
        await tester.ensureVisible(find.text('Weeks'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Weeks'));
        await tester.pumpAndSettle();
        final homeScroll = tester.state<ScrollableState>(scrollable);
        homeScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        var lastOffset = homeScroll.position.pixels;
        for (final label in [
          'Personal EMIs / income',
          'Money records balance',
          'Next 5 weeks',
          'To receive',
          'Next EMI',
          'Next 30 days · to pay',
          'Debt-free',
          'This week',
          'Ask Fynara',
          'Worth knowing',
        ]) {
          await tester.scrollUntilVisible(
            find.text(label),
            240,
            scrollable: scrollable,
          );
          await tester.pumpAndSettle();
          expect(find.text(label), findsWidgets);
          if (label == 'To receive') {
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(find.text('Jeevan'), findsOneWidget);
            expect(find.byTooltip('Remind Jeevan'), findsOneWidget);
          }
          expect(homeScroll.position.pixels, greaterThanOrEqualTo(lastOffset));
          final layoutError = tester.takeException();
          expect(
            layoutError,
            isNull,
            reason:
                '$label: ${layoutError is FlutterError ? layoutError.toStringDeep() : layoutError}',
          );
          lastOffset = homeScroll.position.pixels;
        }
        expect(homeScroll.position.pixels, greaterThan(0));
        await tester.scrollUntilVisible(
          find.text('Your data has not been backed up'),
          240,
          scrollable: scrollable,
        );
        expect(find.text('Your data has not been backed up'), findsOneWidget);

        homeScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Months'),
          240,
          scrollable: scrollable,
        );
        await tester.ensureVisible(find.text('Months'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Months'));
        await tester.pumpAndSettle();
        expect(find.text('Monthly outlook'), findsOneWidget);
        final month = DateTime.now();
        final column = find.byKey(
          ValueKey('home-month-${month.year}-${month.month}'),
        );
        await tester.ensureVisible(column);
        await tester.pumpAndSettle();
        await tester.tap(column);
        await tester.pumpAndSettle();
        expect(
          find.text(DateFormat('MMMM yyyy').format(month)),
          findsOneWidget,
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Weeks'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Weeks'));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.text('Next 5 weeks'),
          -240,
          scrollable: scrollable,
        );
        final forecastWeek = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'forecast-week-',
              ),
        );
        expect(forecastWeek, findsNWidgets(5));
        await tester.ensureVisible(forecastWeek.first);
        await tester.pumpAndSettle();
        await tester.tap(forecastWeek.first);
        await tester.pumpAndSettle();
        expect(find.byTooltip('Close'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'after week flyout');
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        homeScroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Hide amounts'));
        await tester.pumpAndSettle();
        expect(find.text('•••••'), findsWidgets);
        await tester.tap(find.byTooltip('Show amounts'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
      });
    }
  }

  testWidgets('Next EMI records one payment and Undo restores it', (
    tester,
  ) async {
    final db = AppDatabase.test(NativeDatabase.memory());
    final repo = FinanceRepository(db);
    addTearDown(db.close);
    final due = DateTime.now().add(const Duration(days: 1));
    final id = await repo.saveEmi(
      EmisCompanion.insert(
        name: 'Test EMI',
        principalPaise: 200000,
        emiAmountPaise: 100000,
        tenureMonths: 2,
        startDate: due,
        nextDueDate: due,
        frequency: PaymentFrequency.monthly,
        status: EmiStatus.active,
      ),
    );
    await tester.binding.setSurfaceSize(const Size(360, 800));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          financeRepositoryProvider.overrideWithValue(repo),
          backupStatusProvider.overrideWith(
            (ref) async => const BackupStatus(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const DashboardScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byTooltip('Mark as paid'),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byTooltip('Mark as paid'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mark as paid'));
    await tester.pump(const Duration(milliseconds: 500));
    expect((await repo.emiDetail(id)).payments.length, 1);
    expect(find.text('Undo'), findsOneWidget);
    tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed();
    await tester.pump(const Duration(milliseconds: 500));
    expect((await repo.emiDetail(id)).payments, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
