import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/app_theme.dart';
import '../../core/formatters.dart';
import '../../core/providers.dart';
import '../../domain/enums.dart';
import '../../domain/emi_affordability.dart';
import '../../domain/emi_payment_rules.dart';
import '../../shared/finance_display_widgets.dart';
import '../../shared/forms.dart';
import '../../shared/notched_navigation_bar.dart';
import '../../shared/timed_snackbar.dart';
import '../assistant/ask_finkeep_sheet.dart';
import '../emis/emis_screen.dart';
import '../emis/emi_entry_flow.dart';
import '../emis/emi_overview_screen.dart';
import '../money/money_screen.dart';
import '../reminders/upcoming_screen.dart';
import '../settings/backup_settings_section.dart';
import '../settings/settings_screen.dart';
import '../subscriptions/subscriptions_screen.dart';
import 'home_overview.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen>
    with WidgetsBindingObserver {
  Timer? _dayRefresh;
  late DateTime _overviewDay;

  @override
  void initState() {
    super.initState();
    _overviewDay = DateUtils.dateOnly(DateTime.now());
    WidgetsBinding.instance.addObserver(this);
    _scheduleDayRefresh();
  }

  void _scheduleDayRefresh() {
    _dayRefresh?.cancel();
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _dayRefresh = Timer(
      tomorrow.difference(now) + const Duration(seconds: 1),
      () {
        if (!mounted) return;
        _refreshForNewDay();
        _scheduleDayRefresh();
      },
    );
  }

  void _refreshForNewDay() {
    final today = DateUtils.dateOnly(DateTime.now());
    if (today == _overviewDay) return;
    _overviewDay = today;
    ref.invalidate(homeOverviewProvider);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshForNewDay();
      _scheduleDayRefresh();
    }
  }

  @override
  void dispose() {
    _dayRefresh?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref.watch(homeOverviewProvider);
    final hasAnyEmi = ref.watch(
      allEmiDetailsProvider.select(
        (state) => state.valueOrNull?.isNotEmpty ?? false,
      ),
    );
    final private = ref.watch(privacyModeProvider.select((s) => s.enabled));
    final home = _homePalette(context);
    final sections = <Widget>[
      _Header(
        private: private,
        onPrivacy: () => ref
            .read(privacyModeProvider.notifier)
            .setEnabled(
              !ref.read(privacyModeProvider).enabled,
              context: context,
            ),
        onSettings: () => openSettings(context),
      ),
      if (overview == null)
        const Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (!hasAnyEmi &&
          overview.money.isEmpty &&
          overview.subscriptions.isEmpty)
        const _FirstRun()
      else ...[
        if (overview.emis.isNotEmpty || overview.friendEmis.isNotEmpty)
          _Band(child: _OverviewPanel(data: overview)),
        _Band(child: _MoneyBalance(data: overview)),
        _Band(child: _UpcomingPanel(data: overview)),
        if (overview.emis.isNotEmpty)
          _Band(flat: true, child: _DebtFree(data: overview)),
        if (overview.dues.isNotEmpty)
          _Band(flat: true, child: _ThisWeek(data: overview)),
        if (overview.money.isNotEmpty || overview.emis.isNotEmpty)
          const _Band(flat: true, child: _AskFynara()),
        _Band(flat: true, child: _WorthKnowing(data: overview)),
      ],
      BackupReminderBanner(
        onBackUp: () async {
          try {
            await showCreateBackupFlow(context, ref);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Could not save the backup.')),
              );
            }
          }
        },
      ),
    ];
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        extensions: [
          ...theme.extensions.values.where((e) => e is! HomePalette),
          home,
        ],
      ),
      child: Scaffold(
        backgroundColor: home.bg,
        body: Stack(
          children: [
            Positioned.fill(
              child: CustomScrollView(
                slivers: [
                  SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => sections[index],
                      childCount: sections.length - 1,
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.only(
                      bottom:
                          NotchedNavigationMetrics.tabContentPadding(context) +
                          24,
                    ),
                    sliver: SliverToBoxAdapter(child: sections.last),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.paddingOf(context).top,
              child: ColoredBox(color: home.bg),
            ),
          ],
        ),
      ),
    );
  }
}

class _AskFynara extends StatelessWidget {
  const _AskFynara();
  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    const suggestions = [
      'What is due this week?',
      'Who owes me?',
      'When am I debt-free?',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FlatTitle('Ask Fynara'),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(right: 16),
                child: Row(
                  children: [
                    for (final question in suggestions)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(question),
                          backgroundColor: colors.surfaceAlt,
                          labelStyle: TextStyle(
                            color: colors.text,
                            fontSize: 12,
                          ),
                          side: BorderSide(color: colors.line),
                          onPressed: () {
                            ProviderScope.containerOf(context, listen: false)
                                    .read(assistantChatControllerProvider)
                                    .input
                                    .text =
                                question;
                            openAskFinKeep(context);
                          },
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
}

HomePalette _homePalette(BuildContext context) {
  final base = AppTheme.homePaletteOf(context);
  final dark = Theme.of(context).brightness == Brightness.dark;
  final red = dark ? const Color(0xFFFF9A8F) : const Color(0xFFB3261E);
  final green = dark ? const Color(0xFF6FE3B0) : const Color(0xFF0B7A53);
  final blue = dark ? const Color(0xFF8DB0FF) : const Color(0xFF2F5BEA);
  final redTint = dark ? red.withValues(alpha: .14) : const Color(0xFFFDECEA);
  final greenTint = dark
      ? green.withValues(alpha: .14)
      : const Color(0xFFE6F6EF);
  return base.copyWith(
    bg: dark ? const Color(0xFF0B1220) : const Color(0xFFF3F5F9),
    surface: dark ? const Color(0xFF131C2E) : const Color(0xFFFAFBFD),
    surfaceAlt: dark ? const Color(0xFF22304A) : const Color(0xFFEAF0FF),
    line: dark ? const Color(0xFF22304A) : const Color(0xFFE3E8F0),
    text: dark ? const Color(0xFFE8EEF8) : const Color(0xFF0F1B2D),
    text2: dark ? const Color(0xFF9AA9C0) : const Color(0xFF5B6675),
    text3: dark ? const Color(0xFF9AA9C0) : const Color(0xFF5B6675),
    brand: blue,
    incoming: AppTone(green, green, greenTint),
    owe: AppTone(red, red, redTint),
    out: AppTone(
      red,
      dark ? const Color(0xFFFF8479) : const Color(0xFFE0675C),
      redTint,
    ),
    emiTone: AppTone(
      red,
      dark ? const Color(0xFFFF8479) : const Color(0xFFE0675C),
      redTint,
    ),
    bills: AppTone(red, red.withValues(alpha: .72), redTint),
    heroStart: dark ? const Color(0xFF1A2640) : const Color(0xFF0F1B2D),
    heroEnd: dark ? const Color(0xFF1A2640) : const Color(0xFF0F1B2D),
    heroText: const Color(0xFFFFFFFF),
    heroText2: const Color(0xFFA9B8CE),
    heroOut: const Color(0xFFFF9A8F),
  );
}

class _Header extends StatelessWidget {
  const _Header({
    required this.private,
    required this.onPrivacy,
    required this.onSettings,
  });
  final bool private;
  final VoidCallback onPrivacy, onSettings;
  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final greeting = now.hour < 12
        ? 'Good morning'
        : now.hour < 17
        ? 'Good afternoon'
        : 'Good evening';
    final palette = AppTheme.homePaletteOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        MediaQuery.paddingOf(context).top,
        16,
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: AnimatedSwitcher(
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 180),
                        child: Theme.of(context).brightness == Brightness.dark
                            ? Image.asset(
                                'assets/images/fynara_mark_dark.png',
                                key: const ValueKey('dark-logo'),
                                width: 32,
                                height: 32,
                              )
                            : SizedBox(
                                key: const ValueKey('light-logo'),
                                width: 32,
                                height: 32,
                                child: OverflowBox(
                                  maxWidth: 64,
                                  maxHeight: 64,
                                  child: Image.asset(
                                    'assets/images/fynara_mark.png',
                                    width: 64,
                                    height: 64,
                                  ),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Fynara',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(
                                fontSize: 28,
                                color: palette.text,
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                      ),
                    ),
                  ],
                ),
                Text(
                  '$greeting · ${formatShortDate(now, today: now)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 13,
                    color: palette.text2,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: private ? 'Show amounts' : 'Hide amounts',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            style: IconButton.styleFrom(
              backgroundColor: palette.surfaceAlt,
              foregroundColor: palette.text,
            ),
            onPressed: onPrivacy,
            icon: Icon(
              private
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 24,
              semanticLabel: private ? 'Show amounts' : 'Hide amounts',
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            style: IconButton.styleFrom(
              backgroundColor: palette.surfaceAlt,
              foregroundColor: palette.text,
            ),
            onPressed: onSettings,
            icon: const Icon(
              Icons.settings_outlined,
              size: 24,
              semanticLabel: 'Settings',
            ),
          ),
        ],
      ),
    );
  }
}

class _Band extends StatelessWidget {
  const _Band({required this.child, this.flat = false});
  final Widget child;
  final bool flat;
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(16, flat ? 20 : 12, 16, 0),
    child: RepaintBoundary(child: child),
  );
}

class _FlatTitle extends StatelessWidget {
  const _FlatTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: AppTheme.homePaletteOf(context).text2,
      fontSize: 13,
      fontWeight: FontWeight.w700,
    ),
  );
}

class _PanelDivider extends StatelessWidget {
  const _PanelDivider();
  @override
  Widget build(BuildContext context) => Divider(
    height: 1,
    thickness: 1,
    color: AppTheme.homePaletteOf(context).line,
  );
}

class _VerticalPanelDivider extends StatelessWidget {
  const _VerticalPanelDivider();
  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    margin: const EdgeInsets.symmetric(horizontal: 12),
    color: AppTheme.homePaletteOf(context).line,
  );
}

class _OverviewPanel extends StatelessWidget {
  const _OverviewPanel({required this.data});
  final HomeOverview data;
  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _FlatTitle('Overview'),
        const SizedBox(height: 8),
        _EmiCategorySummaries(data: data),
        const SizedBox(height: 12),
        const _PanelDivider(),
        const SizedBox(height: 12),
        _IncomeRecovery(data: data),
      ],
    ),
  );
}

class _UpcomingPanel extends StatelessWidget {
  const _UpcomingPanel({required this.data});
  final HomeOverview data;
  @override
  Widget build(BuildContext context) {
    final attention = data.dues.any((due) => !due.date.isAfter(data.today));
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _FlatTitle('Upcoming'),
          const SizedBox(height: 8),
          if (attention) ...[_TodayStrip(data: data), const _PanelDivider()],
          _ToCollect(data: data),
          const _PanelDivider(),
          _NextPay(data: data),
          const _PanelDivider(),
          _Next30(data: data),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final radius = BorderRadius.circular(20);
    return Material(
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: palette.line, width: 1),
      ),
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }
}

class _AnimatedHomeAmount extends StatefulWidget {
  const _AnimatedHomeAmount({
    required this.id,
    required this.value,
    required this.style,
    this.maskWithSymbol = false,
    this.symbolStyle,
  });
  final String id;
  final int value;
  final TextStyle? style;
  final bool maskWithSymbol;
  final TextStyle? symbolStyle;

  @override
  State<_AnimatedHomeAmount> createState() => _AnimatedHomeAmountState();
}

class _AnimatedHomeAmountState extends State<_AnimatedHomeAmount> {
  static final Set<String> _played = {};
  late final bool _animate = _played.add(widget.id);

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: _animate ? 0 : 1, end: 1),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 300),
    builder: (context, progress, _) => AmountText(
      (widget.value * progress).round(),
      maskWithSymbol: widget.maskWithSymbol,
      symbolStyle: widget.symbolStyle,
      style: widget.style,
    ),
  );
}

TextStyle? _title(BuildContext context) =>
    Theme.of(context).textTheme.titleMedium?.copyWith(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: AppTheme.homePaletteOf(context).text,
    );
TextStyle? _label(BuildContext context) => Theme.of(context)
    .textTheme
    .labelSmall
    ?.copyWith(fontSize: 13, color: AppTheme.colorsOf(context).secondaryText);

class _FirstRun extends StatelessWidget {
  const _FirstRun();
  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    return Column(
      children: [
        _Band(
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [palette.heroStart, palette.heroEnd],
              ),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: palette.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Net owed to you',
                  style: _label(
                    context,
                  )?.copyWith(color: palette.heroText2, fontSize: 13),
                ),
                const SizedBox(height: 8),
                AmountText(
                  0,
                  style: Theme.of(context).textTheme.headlineLarge?.copyWith(
                    color: palette.heroText,
                    fontSize: 40,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
        _Band(
          child: _Card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Start tracking', style: _title(context)),
                const SizedBox(height: 8),
                _FirstRunAction(
                  icon: Icons.account_balance_outlined,
                  label: 'Add an EMI',
                  onTap: () => openEmiEntryFlow(context),
                ),
                _FirstRunAction(
                  icon: Icons.swap_horiz_rounded,
                  label: 'Add money given or borrowed',
                  onTap: () => openFinanceSheet(
                    context,
                    const MoneyFormSheet(
                      initialDirection: MoneyDirection.borrowed,
                    ),
                  ),
                ),
                _FirstRunAction(
                  icon: Icons.autorenew_rounded,
                  label: 'Add a subscription',
                  onTap: () =>
                      openFinanceSheet(context, const SubscriptionFormSheet()),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FirstRunAction extends StatelessWidget {
  const _FirstRunAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 48,
        child: Row(
          children: [
            Icon(icon, size: 21, color: palette.text2),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: palette.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 15,
              color: palette.text2,
            ),
          ],
        ),
      ),
    );
  }
}

class _TodayStrip extends StatelessWidget {
  const _TodayStrip({required this.data});
  final HomeOverview data;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final today = data.dues.where((due) => due.date == data.today).toList();
    final overdue = data.overdueDues;
    final shown = [...overdue, ...today];
    if (shown.isEmpty) return const SizedBox.shrink();
    final incoming = shown.where((due) => due.incoming).toList();
    final outgoing = shown.where((due) => !due.incoming).toList();
    final mixed = incoming.isNotEmpty && outgoing.isNotEmpty;
    final lead = overdue.isNotEmpty ? 'Overdue and today' : 'Today';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _showBreakdown(context, shown, lead, data: data),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: palette.out.tint,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  Icons.priority_high_rounded,
                  size: 20,
                  color: palette.out.text,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Needs attention',
                      style: _label(context)?.copyWith(
                        color: palette.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (incoming.isNotEmpty)
                      _TodayFlowLine(
                        items: incoming,
                        today: data.today,
                        incoming: true,
                      ),
                    if (mixed) const SizedBox(height: 6),
                    if (outgoing.isNotEmpty)
                      _TodayFlowLine(
                        items: outgoing,
                        today: data.today,
                        incoming: false,
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: palette.text2),
            ],
          ),
        ),
      ),
    );
  }
}

class _TodayFlowLine extends StatelessWidget {
  const _TodayFlowLine({
    required this.items,
    required this.today,
    required this.incoming,
  });
  final List<HomeDue> items;
  final DateTime today;
  final bool incoming;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final amount = items.fold<int>(0, (sum, due) => sum + due.amount);
    final names = items
        .map((item) => displayName(item.name))
        .toSet()
        .join(', ');
    final hasOverdue = items.any((item) => item.date.isBefore(today));
    final hasToday = items.any((item) => item.date == today);
    final lead = hasOverdue && hasToday
        ? 'Overdue + today'
        : hasOverdue
        ? 'Overdue'
        : 'Today';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '$lead · ${items.length} ${incoming ? 'to collect' : 'to pay'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: palette.text,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: _SignedAmount(
                incoming ? amount : -amount,
                showSign: false,
                style: _label(
                  context,
                )?.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        Text(
          names,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _label(context)?.copyWith(fontSize: 13, color: palette.text2),
        ),
      ],
    );
  }
}

class _EmiCategorySummaries extends StatelessWidget {
  const _EmiCategorySummaries({required this.data});
  final HomeOverview data;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    Widget summary({
      required EmiCategory category,
      required String title,
      required int amount,
    }) {
      final tone = category == EmiCategory.personal
          ? colors.owe
          : colors.incoming;
      return Expanded(
        child: InkWell(
          key: ValueKey('home-${category.name}-summary'),
          onTap: () {
            final scope = ProviderScope.containerOf(context, listen: false);
            scope.read(emiOverviewCategoryProvider.notifier).state = category;
            scope.read(shellIndexProvider.notifier).state = 1;
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    category == EmiCategory.personal
                        ? Icons.account_balance_outlined
                        : Icons.people_outline,
                    size: 18,
                    color: tone.text,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: colors.text,
                      ),
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 17, color: colors.text2),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _AnimatedHomeAmount(
                    id: 'emi-${category.name}',
                    value: amount,
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: category == EmiCategory.personal
                          ? colors.out.text
                          : colors.incoming.text,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          summary(
            category: EmiCategory.personal,
            title: 'Personal EMI debt',
            amount: data.emiRemaining,
          ),
          const _VerticalPanelDivider(),
          summary(
            category: EmiCategory.givenToFriends,
            title: 'Given-to-others EMI',
            amount: data.friendRemaining,
          ),
        ],
      ),
    );
  }
}

class _IncomeRecovery extends ConsumerWidget {
  const _IncomeRecovery({required this.data});
  final HomeOverview data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = AppTheme.homePaletteOf(context);
    final income = ref.watch(personalEmiIncomeProvider).valueOrNull;
    final percent = personalEmiIncomePercent(data.personalDueThisMonth, income);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (data.emis.isNotEmpty)
            Expanded(
              child: InkWell(
                onTap: () =>
                    openPersonalEmiIncomeInsight(context, ref, data.emis),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Personal EMIs / income',
                      style: TextStyle(
                        fontSize: 13,
                        color: colors.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (percent != null) ...[
                      SizedBox(
                        width: 62,
                        height: 28,
                        child: CustomPaint(
                          painter: _AffordabilityGauge(
                            percent: percent,
                            green: colors.incoming.graphic,
                            amber: AppTheme.colorsOf(context).subscriptions,
                            red: colors.out.graphic,
                            pointer: colors.text,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                    ],
                    Text(
                      percent == null
                          ? 'Add income'
                          : '$percent% · ${personalEmiIncomeZone(percent)}',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: colors.text,
                      ),
                    ),
                    Text(
                      'Scheduled this month',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        color: colors.text2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (data.emis.isNotEmpty && data.friendTotal > 0)
            const _VerticalPanelDivider(),
          if (data.friendTotal > 0)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Repayment progress',
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.text,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${(data.friendPaid * 100 / data.friendTotal).round()}% received',
                      textAlign: TextAlign.left,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: colors.incoming.text,
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AmountText(
                      data.friendPaid,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: colors.text,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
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

class _AffordabilityGauge extends CustomPainter {
  const _AffordabilityGauge({
    required this.percent,
    required this.green,
    required this.amber,
    required this.red,
    required this.pointer,
  });
  final int percent;
  final Color green, amber, red, pointer;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height - 1);
    final radius = math.min(size.width / 2 - 4, size.height - 4);
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    for (final (index, color) in [green, amber, red].indexed) {
      canvas.drawArc(
        rect,
        math.pi + index * math.pi / 3 + .05,
        math.pi / 3 - .1,
        false,
        paint..color = color,
      );
    }
    final angle = math.pi + math.pi * (percent / 100).clamp(0.0, 1.0);
    canvas.drawCircle(
      center + Offset(math.cos(angle) * radius, math.sin(angle) * radius),
      3.5,
      Paint()..color = pointer,
    );
  }

  @override
  bool shouldRepaint(covariant _AffordabilityGauge old) =>
      old.percent != percent ||
      old.green != green ||
      old.amber != amber ||
      old.red != red ||
      old.pointer != pointer;
}

double _chartHeight(int value, int maxValue, double maxHeight) =>
    value <= 0 || maxValue <= 0
    ? 0
    : math.max(10, maxHeight * math.sqrt(value / maxValue));

class _MonthlyProjection extends StatefulWidget {
  const _MonthlyProjection({required this.data});
  final HomeOverview data;

  @override
  State<_MonthlyProjection> createState() => _MonthlyProjectionState();
}

class _MonthlyProjectionState extends State<_MonthlyProjection> {
  DateTime? _selectedMonth;

  void _openMonth(BuildContext context, HomeMonth month) {
    final colors = AppTheme.homePaletteOf(context);
    showDialog<void>(
      context: context,
      builder: (sheetContext) => Dialog(
        backgroundColor: colors.surface,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 440,
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .74,
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  DateFormat('MMMM yyyy').format(month.start),
                  style: Theme.of(sheetContext).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text(
                  'Future unpaid dues · overdue shown separately',
                  style: TextStyle(fontSize: 13, color: colors.text2),
                ),
                const SizedBox(height: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Coming in',
                          style: TextStyle(color: colors.text2),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: AmountText(
                              month.incoming,
                              maxLines: 1,
                              style: TextStyle(
                                color: colors.incoming.text,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Text(
                          'Going out',
                          style: TextStyle(color: colors.text2),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: AmountText(
                              month.outgoing,
                              maxLines: 1,
                              style: TextStyle(
                                color: colors.out.text,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (month.items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Center(
                      child: Text(
                        'Nothing scheduled for this month',
                        style: TextStyle(color: colors.text2),
                      ),
                    ),
                  )
                else
                  Flexible(
                    fit: FlexFit.loose,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: month.items.length,
                      itemBuilder: (_, index) {
                        final item = month.items[index];
                        return FlowRow(
                          item: item,
                          today: widget.data.today,
                          onTap: () {
                            Navigator.pop(sheetContext);
                            _openDue(context, item, widget.data);
                          },
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.homePaletteOf(context);
    final largest = widget.data.months.fold<int>(
      0,
      (value, month) =>
          math.max(value, math.max(month.incoming, month.outgoing)),
    );
    double height(int value) => _chartHeight(value, largest, 50);
    final private = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(privacyModeProvider).enabled;
    final selected =
        widget.data.months
            .where((month) => month.start == _selectedMonth)
            .firstOrNull ??
        widget.data.months.firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Monthly outlook', style: _title(context)),
            const SizedBox(height: 4),
            Text(
              'Next 6 months · future unpaid dues; overdue shown above',
              style: TextStyle(fontSize: 12, color: colors.text2),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: RepaintBoundary(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 300),
              builder: (context, grow, _) => Row(
                children: [
                  for (final month in widget.data.months)
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: private
                            ? '${DateFormat('MMMM yyyy').format(month.start)}, amounts hidden'
                            : '${DateFormat('MMMM yyyy').format(month.start)}, coming in ${formatMoney(month.incoming)}, going out ${formatMoney(month.outgoing)}',
                        child: InkWell(
                          key: ValueKey(
                            'home-month-${month.start.year}-${month.start.month}',
                          ),
                          onTap: () {
                            setState(() => _selectedMonth = month.start);
                            _openMonth(context, month);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 5),
                            decoration: BoxDecoration(
                              color: selected?.start == month.start
                                  ? colors.surfaceAlt
                                  : null,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Column(
                              children: [
                                SizedBox(
                                  height: 51,
                                  child: Align(
                                    alignment: Alignment.bottomCenter,
                                    child: Container(
                                      width: 13,
                                      height: height(month.incoming) * grow,
                                      decoration: BoxDecoration(
                                        color: colors.incoming.graphic,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                SizedBox(
                                  height: 51,
                                  child: Align(
                                    alignment: Alignment.topCenter,
                                    child: Container(
                                      width: 13,
                                      height: height(month.outgoing) * grow,
                                      decoration: BoxDecoration(
                                        color: colors.out.graphic,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  DateFormat('MMM').format(month.start),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: colors.text2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        Wrap(
          spacing: 16,
          children: [
            Text(
              '● Expected in',
              style: TextStyle(fontSize: 12, color: colors.incoming.text),
            ),
            Text(
              '● Due out',
              style: TextStyle(fontSize: 12, color: colors.out.text),
            ),
          ],
        ),
        if (selected != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 4,
              children: [
                Text(
                  '${DateFormat('MMM').format(selected.start)} · expected in',
                  style: TextStyle(color: colors.text2, fontSize: 12),
                ),
                AmountText(
                  selected.incoming,
                  style: TextStyle(
                    color: colors.incoming.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  '· due out',
                  style: TextStyle(color: colors.text2, fontSize: 12),
                ),
                AmountText(
                  selected.outgoing,
                  style: TextStyle(
                    color: colors.out.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _MoneyBalance extends StatefulWidget {
  const _MoneyBalance({required this.data});
  final HomeOverview data;
  @override
  State<_MoneyBalance> createState() => _MoneyBalanceState();
}

class _MoneyBalanceState extends State<_MoneyBalance> {
  static bool _lastMonths = false;
  bool _months = _lastMonths;
  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final card = AppTheme.netCardOf(context);
    final data = widget.data;
    final net = data.toCollect - data.toPay;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _FlatTitle('Money'),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Money records balance',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: palette.text,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'About money records balance',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.info_outline, size: 20, color: palette.text2),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  backgroundColor: palette.surface,
                  showDragHandle: true,
                  builder: (sheetContext) => SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Money records balance',
                            style: _title(sheetContext),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Outstanding Money lent minus Money borrowed. Personal EMIs and repayment agreements given to others are shown separately above so overlapping records are not merged here.',
                            style: Theme.of(sheetContext).textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: _AnimatedHomeAmount(
              id: 'money-balance',
              value: net,
              maskWithSymbol: true,
              symbolStyle: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: card.muted,
              ),
              style: Theme.of(context).textTheme.displayLarge?.copyWith(
                color: net >= 0 ? palette.incoming.text : palette.out.text,
                fontSize: 28,
                height: 1,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _HeroFlowChip(
                  label: 'Lent',
                  amount: data.toCollect,
                  ink: palette.incoming.text,
                  muted: card.muted,
                  icon: Icons.arrow_drop_up_rounded,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _HeroFlowChip(
                  label: 'Borrowed',
                  amount: data.toPay,
                  ink: palette.out.text,
                  muted: card.muted,
                  icon: Icons.arrow_drop_down_rounded,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Weeks')),
              ButtonSegment(value: true, label: Text('Months')),
            ],
            selected: {_months},
            onSelectionChanged: (value) => setState(() {
              _months = value.first;
              _lastMonths = _months;
            }),
          ),
          const SizedBox(height: 8),
          if (_months)
            _MonthlyProjection(data: data)
          else
            _Forecast(data: data),
          const SizedBox(height: 12),
          const _PanelDivider(),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Total debt',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: card.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'EMIs + borrowed',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: card.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: _SignedAmount(
                  -data.totalDebt,
                  showSign: false,
                  color: card.redText,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroFlowChip extends StatelessWidget {
  const _HeroFlowChip({
    required this.label,
    required this.amount,
    required this.ink,
    required this.muted,
    required this.icon,
  });
  final String label;
  final int amount;
  final Color ink, muted;
  final IconData icon;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      CircleAvatar(
        radius: 11,
        backgroundColor: ink.withValues(alpha: .12),
        child: Icon(icon, size: 18, color: ink),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: muted, fontSize: 12),
              ),
              const SizedBox(width: 5),
              AmountText(
                amount,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );
}

class _Forecast extends StatefulWidget {
  const _Forecast({required this.data});
  final HomeOverview data;
  @override
  State<_Forecast> createState() => _ForecastState();
}

class _ForecastState extends State<_Forecast>
    with SingleTickerProviderStateMixin {
  static bool _hasAnimated = false;
  DateTime? _selectedWeekStart;
  late final AnimationController _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: _hasAnimated ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    if (!_hasAnimated) {
      _hasAnimated = true;
      _grow.forward();
    }
  }

  @override
  void didUpdateWidget(covariant _Forecast oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data.today != widget.data.today) {
      _selectedWeekStart = null;
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final private = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(privacyModeProvider).enabled;
    final palette = AppTheme.homePaletteOf(context);
    final incoming = palette.incoming;
    final weeks = widget.data.weeks;
    final heavy = widget.data.heaviestDueDay;
    final maxIn = weeks.fold<int>(
      0,
      (max, week) => math.max(max, week.incoming),
    );
    final maxOut = weeks.fold<int>(
      0,
      (max, week) => math.max(max, week.outgoing),
    );
    final maxValue = math.max(maxIn, maxOut);
    double fullHeight(int value) => _chartHeight(value, maxValue, 40);
    final upperHeight = maxIn == 0 ? 16.0 : fullHeight(maxIn) + 20;
    final lowerHeight = maxOut == 0 ? 16.0 : fullHeight(maxOut) + 20;
    final selectedIndex = weeks.indexWhere(
      (week) => week.start == _selectedWeekStart,
    );
    final selected = selectedIndex < 0 ? 0 : selectedIndex;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Next 5 weeks',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: palette.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (heavy != null)
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Heaviest ${formatShortDate(heavy.date, today: widget.data.today)} · ',
                        style: TextStyle(color: palette.text2, fontSize: 12),
                      ),
                      _SignedAmount(
                        -widget.data.heaviestDueDayAmount,
                        color: palette.out.text,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Text(
                'Tap a week',
                style: TextStyle(color: palette.text2, fontSize: 12),
              ),
          ],
        ),
        const SizedBox(height: 8),
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _grow,
            builder: (context, _) => Row(
              children: [
                for (var i = 0; i < weeks.length; i++)
                  Expanded(
                    child: Semantics(
                      key: ValueKey(
                        'forecast-week-${weeks[i].start.year}-${weeks[i].start.month}-${weeks[i].start.day}',
                      ),
                      button: true,
                      label: private
                          ? '${formatWeekRange(weeks[i].start, today: widget.data.today)}, amounts hidden'
                          : '${formatWeekRange(weeks[i].start, today: widget.data.today)}, ${formatMoney(weeks[i].incoming)} in, ${formatMoney(weeks[i].outgoing)} out',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() => _selectedWeekStart = weeks[i].start);
                          _showBreakdown(
                            context,
                            weeks[i].items,
                            formatWeekRange(
                              weeks[i].start,
                              today: widget.data.today,
                            ),
                            data: widget.data,
                          );
                        },
                        child: _ForecastWeekColumn(
                          week: weeks[i],
                          today: widget.data.today,
                          selected: selected == i,
                          maxValue: maxValue,
                          upperHeight: upperHeight,
                          lowerHeight: lowerHeight,
                          grow: MediaQuery.disableAnimationsOf(context)
                              ? 1
                              : _grow.value,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            CircleAvatar(radius: 3, backgroundColor: incoming.graphic),
            const SizedBox(width: 5),
            Text(
              'In',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: incoming.text,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 14),
            CircleAvatar(radius: 3, backgroundColor: palette.out.graphic),
            const SizedBox(width: 5),
            Text(
              'Out',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: palette.out.text,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ForecastWeekColumn extends StatelessWidget {
  const _ForecastWeekColumn({
    required this.week,
    required this.today,
    required this.selected,
    required this.maxValue,
    required this.upperHeight,
    required this.lowerHeight,
    required this.grow,
  });
  final HomeWeek week;
  final DateTime today;
  final bool selected;
  final int maxValue;
  final double upperHeight, lowerHeight;
  final double grow;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final incoming = palette.incoming;
    double height(int value) => _chartHeight(value, maxValue, 40) * grow;
    final inHeight = height(week.incoming);
    final outHeight = height(week.outgoing);
    final labelStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
      fontSize: 12,
      fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
    );
    return Container(
      decoration: BoxDecoration(
        color: selected ? palette.surfaceAlt : null,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          SizedBox(
            height: upperHeight + lowerHeight,
            child: Stack(
              children: [
                if (inHeight > 0) ...[
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: lowerHeight + inHeight + 4,
                    height: 16,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _SignedAmount(
                        week.incoming,
                        compact: true,
                        color: incoming.text,
                        style: labelStyle,
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: lowerHeight,
                    child: Center(
                      child: Container(
                        width: 12,
                        height: inHeight,
                        decoration: BoxDecoration(
                          color: incoming.graphic,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ),
                ],
                if (outHeight > 0) ...[
                  Positioned(
                    left: 0,
                    right: 0,
                    top: upperHeight,
                    child: Center(
                      child: Container(
                        width: 12,
                        height: outHeight,
                        decoration: BoxDecoration(
                          color: palette.out.graphic,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: upperHeight + outHeight + 4,
                    height: 16,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: _SignedAmount(
                        -week.outgoing,
                        compact: true,
                        color: palette.out.text,
                        style: labelStyle,
                      ),
                    ),
                  ),
                ],
                if (week.incoming == 0 && week.outgoing == 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: upperHeight - 3,
                    child: Center(
                      child: CircleAvatar(
                        radius: 3,
                        backgroundColor: palette.text2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              formatShortDate(week.start, today: today),
              textAlign: TextAlign.center,
              maxLines: 2,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: selected ? palette.text : palette.text2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Next30 extends StatefulWidget {
  const _Next30({required this.data});
  final HomeOverview data;

  @override
  State<_Next30> createState() => _Next30State();
}

class _Next30State extends State<_Next30> {
  String? _selectedType;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final items = widget.data.next30Outgoing;
    final parts = [
      ('EMI', 'emi', palette.emiTone.graphic),
      ('Money', 'money', palette.owe.graphic),
      ('Bills', 'subscription', palette.bills.graphic),
    ];
    final breakdown = [
      for (final part in parts)
        (
          part.$1,
          part.$2,
          part.$3,
          items
              .where((item) => item.type == part.$2)
              .fold<int>(0, (sum, item) => sum + item.amount),
        ),
    ]..sort((a, b) => b.$4.compareTo(a.$4));
    final total = breakdown.fold<int>(0, (sum, part) => sum + part.$4);
    assert(total == widget.data.next30OutgoingTotal);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Next 30 days · to pay', style: _title(context)),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: _SignedAmount(
                -total,
                showSign: false,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (final part in breakdown.where((part) => part.$4 > 0)) ...[
          InkWell(
            onTap: () => setState(
              () => _selectedType = _selectedType == part.$2 ? null : part.$2,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  CircleAvatar(radius: 4, backgroundColor: part.$3),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      part.$1,
                      style: _label(context)?.copyWith(color: palette.text2),
                    ),
                  ),
                  _SignedAmount(
                    -part.$4,
                    showSign: false,
                    style: _label(context)?.copyWith(
                      color: palette.out.text,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 38,
                    child: Text(
                      '${total == 0 ? 0 : (100 * part.$4 / total).round()}%',
                      textAlign: TextAlign.right,
                      style: _label(context)?.copyWith(color: palette.text2),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    _selectedType == part.$2
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                    color: palette.text2,
                  ),
                ],
              ),
            ),
          ),
          if (_selectedType == part.$2)
            for (final due in items.where((item) => item.type == part.$2))
              InkWell(
                onTap: () => _openDue(context, due, widget.data),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 5, 0, 5),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${displayName(due.name)} · ${formatShortDate(due.date, today: widget.data.today)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _label(context)?.copyWith(color: palette.text),
                        ),
                      ),
                      AmountText(
                        due.amount,
                        style: _label(context)?.copyWith(
                          color: palette.out.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ],
    );
  }
}

class _DebtFree extends StatelessWidget {
  const _DebtFree({required this.data});
  final HomeOverview data;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final paid = data.emis.fold<int>(0, (sum, item) => sum + item.paidPaise);
    final left = data.emis.fold<int>(
      0,
      (sum, item) => sum + item.remainingBalancePaise,
    );
    final paidCount = data.emis.fold<int>(
      0,
      (sum, item) => sum + item.paidInstallments,
    );
    final installmentCount = data.emis.fold<int>(
      0,
      (sum, item) => sum + item.emi.tenureMonths,
    );
    final ringPaid = paid + left > 0 ? paid : paidCount;
    final ringLeft = paid + left > 0 ? left : installmentCount - paidCount;
    final progress = ringPaid + ringLeft > 0
        ? ringPaid / (ringPaid + ringLeft)
        : 0.0;
    final hasPausedEmi = data.emis.any(
      (item) => item.emi.status == EmiStatus.paused,
    );
    final endings = [
      for (final item in data.emis)
        if (item.emi.status != EmiStatus.paused)
          (
            item,
            item.installments
                .lastWhere((installment) => !installment.isPaid)
                .dueDate,
          ),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final firstEnd = endings.firstOrNull?.$2;
    final lastEnd = hasPausedEmi ? null : data.debtFreeDate;
    final lastNames = lastEnd == null
        ? ''
        : endings
              .where((item) => item.$2 == lastEnd)
              .map((item) => displayName(item.$1.emi.name))
              .join(' & ');
    final months = lastEnd == null
        ? 0
        : math.max(
            0,
            (lastEnd.year - data.today.year) * 12 +
                lastEnd.month -
                data.today.month,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (data.emis.isNotEmpty) ...[
          const _FlatTitle('Debt-free'),
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox.square(
                dimension: 72,
                child: _DebtProgressRing(
                  paid: ringPaid,
                  left: ringLeft,
                  percentage: (progress * 100).round(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    lastEnd == null
                        ? Text(
                            'Debt-free date unavailable while an EMI is paused',
                            style: _label(
                              context,
                            )?.copyWith(color: palette.text2),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '$months ${months == 1 ? 'month' : 'months'} to go · ${formatMonthYear(lastEnd)}',
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(
                                      color: palette.text,
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Next to finish: ${displayName(endings.first.$1.emi.name)} · ${formatShortDate(firstEnd!, today: data.today)}',
                                style: _label(
                                  context,
                                )?.copyWith(color: palette.text2),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Last: $lastNames · ${formatMonthYear(lastEnd)}',
                                style: _label(
                                  context,
                                )?.copyWith(color: palette.text2),
                              ),
                            ],
                          ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () {
                          ProviderScope.containerOf(context, listen: false)
                                  .read(assistantChatControllerProvider)
                                  .input
                                  .text =
                              'What if I prepay my remaining EMIs?';
                          openAskFinKeep(context);
                        },
                        icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                        label: const Text('What if I prepay?'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _DebtProgressRing extends StatefulWidget {
  const _DebtProgressRing({
    required this.paid,
    required this.left,
    required this.percentage,
  });

  final int paid, left, percentage;

  @override
  State<_DebtProgressRing> createState() => _DebtProgressRingState();
}

class _DebtProgressRingState extends State<_DebtProgressRing>
    with SingleTickerProviderStateMixin {
  static bool _hasAnimated = false;
  late final AnimationController _grow = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: _hasAnimated ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    if (!_hasAnimated) {
      _hasAnimated = true;
      _grow.forward();
    }
  }

  @override
  void dispose() {
    _grow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _grow,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${widget.percentage}%',
                    style: _label(context)?.copyWith(
                      color: palette.text,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      height: 1,
                    ),
                  ),
                  Text(
                    'paid',
                    style: _label(context)?.copyWith(
                      color: palette.text2,
                      fontSize: 10,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        builder: (context, child) => CustomPaint(
          painter: _DonutPainter(
            [widget.paid, widget.left],
            [palette.incoming.graphic, palette.surfaceAlt],
            palette.surfaceAlt,
            MediaQuery.disableAnimationsOf(context) ? 1 : _grow.value,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  const _DonutPainter(this.values, this.colors, this.track, this.grow);
  final List<int> values;
  final List<Color> colors;
  final Color track;
  final double grow;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(6);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8;
    canvas.drawArc(rect, 0, 2 * math.pi, false, paint..color = track);
    final total = values.fold<int>(0, (n, e) => n + e);
    if (total == 0) return;
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = 2 * math.pi * values[i] / total;
      if (sweep > 0) {
        canvas.drawArc(
          rect,
          start,
          sweep * grow,
          false,
          paint..color = colors[i],
        );
      }
      start += sweep;
    }
    for (final fraction in const [.25, .5, .75]) {
      final angle = -math.pi / 2 + 2 * math.pi * fraction;
      final center =
          rect.center +
          Offset(
            math.cos(angle) * rect.width / 2,
            math.sin(angle) * rect.height / 2,
          );
      canvas.drawCircle(center, 2.5, Paint()..color = colors.first);
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) =>
      old.track != track ||
      old.grow != grow ||
      old.values.toString() != values.toString() ||
      old.colors.toString() != colors.toString();
}

class _ToCollect extends StatefulWidget {
  const _ToCollect({required this.data});
  final HomeOverview data;

  @override
  State<_ToCollect> createState() => _ToCollectState();
}

class _ToCollectState extends State<_ToCollect> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final palette = AppTheme.homePaletteOf(context);
    final totals = <String, int>{};
    final dates = <String, DateTime>{};
    final partlyPaid = <String, bool>{};
    var later = 0;
    final windowEnd = data.today.add(const Duration(days: 35));
    for (final detail in data.money) {
      if (detail.record.direction != MoneyDirection.given ||
          detail.summary.remainingAmountPaise <= 0) {
        continue;
      }
      final name = detail.record.personName;
      totals.update(
        name,
        (value) => value + detail.summary.remainingAmountPaise,
        ifAbsent: () => detail.summary.remainingAmountPaise,
      );
      partlyPaid[name] =
          (partlyPaid[name] ?? false) || detail.summary.repaidAmountPaise > 0;
      final due = detail.record.dueDate;
      if (due != null) {
        if (dates[name] == null || due.isBefore(dates[name]!)) {
          dates[name] = due;
        }
        if (!due.isBefore(windowEnd)) {
          later += detail.summary.remainingAmountPaise;
        }
      }
    }
    final people = totals.keys.toList()
      ..sort((a, b) {
        final aDate = dates[a], bDate = dates[b];
        if (aDate == null) return bDate == null ? a.compareTo(b) : 1;
        if (bDate == null) return -1;
        return aDate.compareTo(bDate);
      });
    Color dueColor(DateTime? due) {
      if (due == null) return palette.text2;
      final days = DateUtils.dateOnly(
        due,
      ).difference(DateUtils.dateOnly(data.today)).inDays;
      if (days < 0) return palette.out.text;
      if (days <= 7) return palette.incoming.text;
      return palette.text2;
    }

    String receivableStatus(String name) {
      final status = partlyPaid[name] == true ? 'Partly paid' : 'Unpaid';
      final due = dates[name];
      if (due == null) return '$status · No due date';
      return '$status · ${formatShortDate(due, today: data.today)} · '
          '${formatDayDistance(due, data.today, alwaysDays: true)}';
    }

    Future<void> remind(String name) async {
      final message =
          'Hi ${displayName(name)}, a gentle reminder about '
          'the amount due. '
          'Please send it when you can. Thank you!';
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          text: message,
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: palette.incoming.tint,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.south_west_rounded,
                    size: 20,
                    color: palette.incoming.text,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'To receive',
                        style: _label(context)?.copyWith(
                          fontSize: 13,
                          color: palette.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: _SignedAmount(
                          data.toCollect,
                          showSign: false,
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(
                                color: palette.incoming.text,
                                fontSize: 28,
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
                Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: palette.incoming.text,
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          for (final name in people)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 11,
                    backgroundColor: palette.incoming.tint,
                    child: Text(
                      name.isEmpty ? '?' : name[0].toUpperCase(),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: palette.incoming.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName(name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _label(context)?.copyWith(color: palette.text),
                        ),
                        Text(
                          receivableStatus(name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: _label(context)?.copyWith(
                            color: dueColor(dates[name]),
                            fontWeight: dates[name] == null
                                ? FontWeight.w500
                                : FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _SignedAmount(
                      totals[name]!,
                      showSign: false,
                      style: _label(context)?.copyWith(
                        color: palette.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remind ${displayName(name)}',
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.send_outlined,
                      size: 18,
                      color: palette.incoming.text,
                    ),
                    onPressed: () => remind(name),
                  ),
                ],
              ),
            ),
        if (people.isEmpty) Text('Nothing to receive', style: _label(context)),
        if (_expanded && later > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                _SignedAmount(later, showSign: false, style: _label(context)),
                Text(' later', style: _label(context)),
              ],
            ),
          ),
        if (_expanded)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => _tab(context, 2),
              child: const Text('See all'),
            ),
          ),
      ],
    );
  }
}

class _NextPay extends StatelessWidget {
  const _NextPay({required this.data});
  final HomeOverview data;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final upcoming = data.dues.where((due) => due.type == 'emi').toList();
    final date = upcoming.firstOrNull?.date;
    final sameDay = date == null
        ? upcoming
        : upcoming.where((due) => due.date == date).toList();
    final total = sameDay.fold<int>(0, (sum, due) => sum + due.amount);
    final dayText = date == null
        ? 'No EMI due'
        : formatDayDistance(date, data.today, alwaysDays: true);
    final daysUntilDue = date == null
        ? null
        : DateUtils.dateOnly(
            date,
          ).difference(DateUtils.dateOnly(data.today)).inDays;
    final overdue = daysUntilDue != null && daysUntilDue < 0;
    final dueColor = overdue ? palette.out.text : palette.emiTone.text;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _tab(context, 1),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CustomPaint(
                foregroundPainter: daysUntilDue == null
                    ? null
                    : _CountdownBorderPainter(
                        progress: (1 - daysUntilDue / 30).clamp(0.0, 1.0),
                        color: dueColor,
                        track: palette.line,
                      ),
                child: Container(
                  width: 52,
                  constraints: const BoxConstraints(minHeight: 64),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: overdue ? palette.out.tint : palette.emiTone.tint,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (date == null)
                        Icon(
                          Icons.calendar_month_outlined,
                          size: 24,
                          color: palette.emiTone.text,
                        )
                      else
                        Text(
                          '${date.day}',
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(
                                fontSize: 25,
                                fontWeight: FontWeight.w800,
                                color: dueColor,
                              ),
                        ),
                      Text(
                        'EMI',
                        style: _label(context)?.copyWith(
                          color: dueColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Next EMI',
                      style: _label(context)?.copyWith(
                        fontSize: 13,
                        color: palette.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    if (overdue)
                      Text.rich(
                        TextSpan(
                          children: [
                            const TextSpan(
                              text: 'Overdue ',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            TextSpan(
                              text: plural(-daysUntilDue, 'day'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(fontSize: 22, color: dueColor),
                      )
                    else
                      Text(
                        dayText,
                        style: Theme.of(context).textTheme.headlineSmall
                            ?.copyWith(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: dueColor,
                            ),
                      ),
                    if (date != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        formatWeekdayShortDate(date, today: data.today),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: overdue ? palette.out.text : palette.text,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 3,
                        children: [
                          Text(
                            '${sameDay.length} ${sameDay.length == 1 ? 'payment' : 'payments'} ·',
                            style: _label(context),
                          ),
                          _SignedAmount(
                            -total,
                            showSign: false,
                            style: _label(
                              context,
                            )?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${displayName(sameDay.first.name)}${sameDay.length > 1 ? ' +${sameDay.length - 1} more' : ''}',
                        maxLines: 2,
                        style: _label(context)?.copyWith(color: palette.text2),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (sameDay.length == 1)
                _HomeMarkPaid(due: sameDay.first, data: data, compact: true)
              else
                Icon(Icons.chevron_right, size: 18, color: dueColor),
            ],
          ),
        ),
      ),
    );
  }
}

class _CountdownBorderPainter extends CustomPainter {
  const _CountdownBorderPainter({
    required this.progress,
    required this.color,
    required this.track,
  });
  final double progress;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3),
          const Radius.circular(13),
        ),
      );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    canvas.drawPath(path, paint..color = track);
    if (progress <= 0) return;
    final metric = path.computeMetrics().first;
    canvas.drawPath(
      metric.extractPath(0, metric.length * progress),
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(covariant _CountdownBorderPainter old) =>
      old.progress != progress || old.color != color || old.track != track;
}

class _HomeMarkPaid extends ConsumerStatefulWidget {
  const _HomeMarkPaid({
    required this.due,
    required this.data,
    this.compact = false,
  });
  final HomeDue due;
  final HomeOverview data;
  final bool compact;

  @override
  ConsumerState<_HomeMarkPaid> createState() => _HomeMarkPaidState();
}

class _HomeMarkPaidState extends ConsumerState<_HomeMarkPaid> {
  bool _saving = false;

  Future<void> _markPaid() async {
    if (_saving) return;
    final detail = widget.data.emis
        .where((item) => item.emi.id == widget.due.id)
        .firstOrNull;
    final installment = detail?.nextUnpaidInstallment;
    if (detail == null ||
        installment == null ||
        detail.emi.status == EmiStatus.paused) {
      return;
    }
    setState(() => _saving = true);
    final repository = ref.read(financeRepositoryProvider);
    try {
      final recorded = await repository.markEmiPaid(
        detail.emi.id,
        expectedDueDate: installment.dueDate,
        expectedInstallmentNumber: installment.number,
        paidEarly: !isWithinEmiPaymentWindow(
          installment.dueDate,
          DateTime.now(),
        ),
      );
      if (!mounted) return;
      if (!recorded) {
        showTimedSnackBar(
          ScaffoldMessenger.of(context),
          const SnackBar(
            content: Text('Installment already recorded or unavailable'),
            duration: Duration(seconds: 4),
          ),
        );
        return;
      }
      final updated = await repository.emiDetail(detail.emi.id);
      if (!mounted) return;
      final payment = updated.payments
          .where((item) => item.installmentNumber == installment.number)
          .firstOrNull;
      showTimedSnackBar(
        ScaffoldMessenger.of(context),
        SnackBar(
          content: const Text('Marked paid'),
          duration: const Duration(seconds: 4),
          action: payment == null
              ? null
              : SnackBarAction(
                  label: 'Undo',
                  onPressed: () async {
                    try {
                      await repository.revertEmiPayment(
                        detail.emi.id,
                        payment.id,
                      );
                    } catch (_) {
                      if (mounted) {
                        showTimedSnackBar(
                          ScaffoldMessenger.of(context),
                          const SnackBar(
                            content: Text('Could not undo payment'),
                            duration: Duration(seconds: 4),
                          ),
                        );
                      }
                    }
                  },
                ),
        ),
      );
    } catch (_) {
      if (mounted) {
        showTimedSnackBar(
          ScaffoldMessenger.of(context),
          const SnackBar(
            content: Text('Could not record payment'),
            duration: Duration(seconds: 4),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => widget.compact
      ? Tooltip(
          message: 'Mark as paid',
          child: TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            onPressed: _saving ? null : _markPaid,
            child: const Text(
              'Mark as paid',
              maxLines: 2,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11),
            ),
          ),
        )
      : TextButton.icon(
          onPressed: _saving ? null : _markPaid,
          icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
          label: const Text('Mark as paid'),
        );
}

class _WorthKnowing extends StatefulWidget {
  const _WorthKnowing({required this.data});
  final HomeOverview data;

  @override
  State<_WorthKnowing> createState() => _WorthKnowingState();
}

class _WorthKnowingState extends State<_WorthKnowing> {
  final _dismissed = <String>{};

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final palette = AppTheme.homePaletteOf(context);
    final subscription = data.dues
        .where(
          (due) => due.type == 'subscription' && !due.date.isBefore(data.today),
        )
        .firstOrNull;
    final endings = data.emis.toList()
      ..sort(
        (a, b) =>
            a.installments.last.dueDate.compareTo(b.installments.last.dueDate),
      );
    final subscriptionKey = subscription == null
        ? ''
        : 'sub-${subscription.id}';
    final endingKey = endings.isEmpty ? '' : 'emi-${endings.first.emi.id}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _FlatTitle('Worth knowing'),
        const SizedBox(height: 8),
        if ((subscription == null || _dismissed.contains(subscriptionKey)) &&
            (endings.isEmpty || _dismissed.contains(endingKey)))
          Text(
            _dismissed.isEmpty
                ? 'No upcoming changes to flag'
                : 'Nothing else to show',
            style: TextStyle(color: palette.text2, fontSize: 13),
          ),
        if (subscription != null && !_dismissed.contains(subscriptionKey))
          Dismissible(
            key: ValueKey(subscriptionKey),
            direction: DismissDirection.endToStart,
            background: _dismissBackground(palette),
            onDismissed: (_) => setState(() => _dismissed.add(subscriptionKey)),
            child: _InsightLine(
              icon: Icons.autorenew_outlined,
              tint: palette.bills.tint,
              ink: palette.bills.text,
              text:
                  '${displayName(subscription.name)} renews ${formatDayDistance(subscription.date, data.today, alwaysDays: true)} · ',
              amount: subscription.amount,
              suffix: '',
              incoming: false,
              onTap: () => _openDue(context, subscription, data),
            ),
          ),
        if (subscription != null &&
            !_dismissed.contains(subscriptionKey) &&
            endings.isNotEmpty &&
            !_dismissed.contains(endingKey))
          const _PanelDivider(),
        if (endings.isNotEmpty && !_dismissed.contains(endingKey))
          Dismissible(
            key: ValueKey(endingKey),
            direction: DismissDirection.endToStart,
            background: _dismissBackground(palette),
            onDismissed: (_) => setState(() => _dismissed.add(endingKey)),
            child: _InsightLine(
              icon: Icons.trending_down_outlined,
              tint: palette.emiTone.tint,
              ink: palette.emiTone.text,
              text:
                  '${displayName(endings.first.emi.name)} ends ${formatDayDistance(endings.first.installments.last.dueDate, data.today, alwaysDays: true)} · frees ',
              amount: endings.first.scheduledInstallmentPaise,
              suffix: ' a month',
              incoming: true,
              onTap: () => _tab(context, 1),
            ),
          ),
      ],
    );
  }

  Widget _dismissBackground(HomePalette palette) => Container(
    alignment: Alignment.centerRight,
    padding: const EdgeInsets.only(right: 12),
    color: palette.surfaceAlt,
    child: Icon(Icons.close_rounded, color: palette.text2, size: 18),
  );
}

class _ThisWeek extends StatefulWidget {
  const _ThisWeek({required this.data});
  final HomeOverview data;

  @override
  State<_ThisWeek> createState() => _ThisWeekState();
}

class _ThisWeekState extends State<_ThisWeek> {
  DateTime? _selected;

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final palette = AppTheme.homePaletteOf(context);
    final week = data.dues
        .where(
          (due) =>
              !due.date.isBefore(data.today) &&
              due.date.isBefore(data.today.add(const Duration(days: 7))),
        )
        .toList();
    final selected = _selected ?? data.today;
    final onDay = week.where((due) => due.date == selected).toList();
    final dayNet = onDay.fold<int>(
      0,
      (sum, due) => sum + (due.incoming ? due.amount : -due.amount),
    );
    String subtitleFor(HomeDue due) {
      if (due.type == 'money') {
        final record = data.money
            .where((item) => item.record.id == due.id)
            .firstOrNull;
        final status = (record?.summary.repaidAmountPaise ?? 0) > 0
            ? 'Partly paid'
            : 'Unpaid';
        return '${due.incoming ? 'Money given' : 'Money borrowed'} · $status';
      }
      return switch (due.type) {
        'emi' => 'Personal EMI · Due',
        'friendEmi' => 'Friend repayment · Due',
        _ => 'Bill · Renewal',
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(child: _FlatTitle('This week')),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: palette.text,
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 44),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const UpcomingScreen()),
              ),
              child: const Text('See all ›'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Builder(
                    builder: (context) {
                      final day = data.today.add(Duration(days: i));
                      final dayItems = week
                          .where((due) => due.date == day)
                          .toList();
                      final active = selected == day;
                      return Tooltip(
                        message:
                            '${formatShortDate(day, today: data.today)}: ${dayItems.length} due',
                        child: InkWell(
                          onTap: () => setState(() => _selected = day),
                          borderRadius: BorderRadius.circular(22),
                          child: Container(
                            width: double.infinity,
                            height:
                                64 +
                                math.max(
                                      0,
                                      MediaQuery.textScalerOf(
                                            context,
                                          ).scale(16) -
                                          16,
                                    ) *
                                    7,
                            decoration: BoxDecoration(
                              color: i == 0
                                  ? palette.text
                                  : active
                                  ? palette.surfaceAlt
                                  : palette.surface,
                              borderRadius: BorderRadius.circular(22),
                              border: active && i != 0
                                  ? Border.all(color: palette.line)
                                  : null,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  const [
                                    'M',
                                    'T',
                                    'W',
                                    'T',
                                    'F',
                                    'S',
                                    'S',
                                  ][day.weekday - 1],
                                  style: _label(context)?.copyWith(
                                    fontSize: 12,
                                    color: i == 0
                                        ? palette.surface
                                        : palette.text3,
                                  ),
                                ),
                                Text(
                                  '${day.day}',
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w700,
                                        color: i == 0
                                            ? palette.surface
                                            : palette.text,
                                      ),
                                ),
                                const SizedBox(height: 4),
                                SizedBox(
                                  height: 8,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (dayItems.any((due) => due.incoming))
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 1,
                                          ),
                                          child: CircleAvatar(
                                            radius: 2.5,
                                            backgroundColor:
                                                palette.incoming.graphic,
                                          ),
                                        ),
                                      if (dayItems.any((due) => !due.incoming))
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 1,
                                          ),
                                          child: CircleAvatar(
                                            radius: 2.5,
                                            backgroundColor:
                                                palette.out.graphic,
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
                    },
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Text(
                '${formatDayDistance(selected, data.today, alwaysDays: true)} · ${formatShortDate(selected, today: data.today)}',
                style: _title(context)?.copyWith(fontSize: 15),
              ),
            ),
            if (onDay.isNotEmpty)
              _SignedAmount(
                dayNet,
                style: _title(context)?.copyWith(fontSize: 15),
              )
            else ...[
              Icon(
                Icons.check_circle_outline,
                size: 18,
                color: palette.incoming.text,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  selected == data.today
                      ? 'Nothing due today'
                      : 'Nothing due on ${formatShortDate(selected, today: data.today)}',
                  style: _label(
                    context,
                  )?.copyWith(color: palette.incoming.text, fontSize: 13),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        if (onDay.isNotEmpty) ...[
          for (final item in onDay.take(3))
            FlowRow(
              item: item,
              today: data.today,
              subtitle: subtitleFor(item),
              onTap: () => _openDue(context, item, data),
            ),
          if (onDay.length > 3)
            TextButton(
              onPressed: () => _showBreakdown(
                context,
                onDay,
                formatShortDate(selected, today: data.today),
                data: data,
              ),
              child: Text('${onDay.length - 3} more'),
            ),
        ],
      ],
    );
  }
}

class _InsightLine extends StatelessWidget {
  const _InsightLine({
    required this.icon,
    required this.tint,
    required this.ink,
    required this.text,
    required this.amount,
    required this.suffix,
    required this.incoming,
    required this.onTap,
  });

  final IconData icon;
  final Color tint, ink;
  final String text, suffix;
  final bool incoming;
  final int amount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(fontSize: 14, color: palette.text);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: tint,
              child: Icon(icon, size: 18, color: ink),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                spacing: 3,
                runSpacing: 2,
                children: [
                  Text(text, style: style),
                  _SignedAmount(incoming ? amount : -amount, style: style),
                  if (suffix.isNotEmpty) Text(suffix, style: style),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: palette.text2),
          ],
        ),
      ),
    );
  }
}

class _SignedAmount extends StatelessWidget {
  const _SignedAmount(
    this.value, {
    this.style,
    this.compact = false,
    this.color,
    this.showSign = true,
  });

  final int value;
  final TextStyle? style;
  final bool compact;
  final Color? color;
  final bool showSign;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final color = value > 0
        ? palette.incoming.text
        : value < 0
        ? palette.out.text
        : palette.text;
    final amountStyle =
        (style ?? Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
            .copyWith(
              color: this.color ?? color,
              fontFeatures: const [FontFeature.tabularFigures()],
            );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSign && value != 0 && !privacyAmountsHidden)
            Text(value > 0 ? '+' : '−', style: amountStyle),
          AmountText(value.abs(), compact: compact, style: amountStyle),
        ],
      ),
    );
  }
}

class FlowRow extends StatelessWidget {
  const FlowRow({
    super.key,
    required this.item,
    required this.today,
    required this.onTap,
    this.subtitle,
  });
  final HomeDue item;
  final DateTime today;
  final VoidCallback onTap;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final palette = AppTheme.homePaletteOf(context);
    final tone = switch (item.type) {
      'emi' => palette.emiTone,
      'friendEmi' => palette.incoming,
      'subscription' => palette.bills,
      _ => palette.owe,
    };
    final icon = switch (item.type) {
      'emi' => Icons.account_balance_outlined,
      'friendEmi' => Icons.people_outline,
      'subscription' => Icons.autorenew_outlined,
      _ => Icons.people_outline,
    };
    final category = switch (item.type) {
      'emi' => 'Personal EMI',
      'friendEmi' => 'Friend repayment',
      'subscription' => 'Bill',
      _ => 'Money',
    };
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: tone.tint,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 20, color: tone.graphic),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    displayName(item.name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 15,
                      color: palette.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Wrap(
                    spacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        subtitle ??
                            '$category · ${formatWeekdayShortDate(item.date, today: today)}',
                        style: _label(
                          context,
                        )?.copyWith(fontSize: 13, color: palette.text2),
                      ),
                      if (item.date.isBefore(today))
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: palette.out.tint,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            'Overdue',
                            style: _label(
                              context,
                            )?.copyWith(fontSize: 12, color: palette.out.text),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            _SignedAmount(
              item.incoming ? item.amount : -item.amount,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void _tab(BuildContext context, int index) => ProviderScope.containerOf(
  context,
  listen: false,
).read(shellIndexProvider.notifier).state = index;

void _openDue(BuildContext context, HomeDue item, HomeOverview data) {
  switch (item.type) {
    case 'emi':
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => EmiDetailScreen(item.id)));
    case 'friendEmi':
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => EmiAgreementDetailScreen(item.id),
        ),
      );
    case 'money':
      Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => MoneyDetailScreen(item.id)),
      );
    case 'subscription':
      final sub = data.subscriptions.where((e) => e.id == item.id).firstOrNull;
      if (sub != null) openSubscriptionDetailSheet(context, sub);
  }
}

void _showBreakdown(
  BuildContext context,
  List<HomeDue> items,
  String title, {
  HomeOverview? data,
}) {
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close week details',
    barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: .28),
    transitionDuration: const Duration(milliseconds: 240),
    transitionBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
    pageBuilder: (sheetContext, _, _) => SafeArea(
      child: Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Material(
            color: AppTheme.homePaletteOf(sheetContext).surface,
            borderRadius: const BorderRadius.horizontal(
              left: Radius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.min(
                  MediaQuery.sizeOf(sheetContext).width - 24,
                  430,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(title, style: _title(sheetContext)),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(sheetContext),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * .55,
                      ),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: items.length,
                        itemBuilder: (_, index) {
                          final item = items[index];
                          return FlowRow(
                            item: item,
                            today: data?.today ?? DateTime.now(),
                            onTap: () {
                              if (data == null) return;
                              Navigator.of(sheetContext).pop();
                              _openDue(context, item, data);
                            },
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'In',
                            style: TextStyle(
                              color: AppTheme.homePaletteOf(
                                context,
                              ).incoming.text,
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _SignedAmount(
                            items
                                .where((e) => e.incoming)
                                .fold(0, (n, e) => n + e.amount),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Out',
                            style: TextStyle(
                              color: AppTheme.homePaletteOf(context).out.text,
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _SignedAmount(
                            -items
                                .where((e) => !e.incoming)
                                .fold(0, (n, e) => n + e.amount),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Expanded(child: Text('Net')),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _SignedAmount(
                            items.fold<int>(
                              0,
                              (n, e) => n + (e.incoming ? e.amount : -e.amount),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
