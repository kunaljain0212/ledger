import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../accounts/accounts_screen.dart';
import '../home/home_screen.dart';
import '../statistics/statistics_screen.dart';
import '../transactions/push_to_talk_panel.dart';
import '../transactions/transactions_screen.dart';

/// The main tabbed frame. Four tabs (Home, Accounts, Insights, Activity) with a
/// raised central "Add" action that pushes the amount-first entry flow.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  // `--dart-define=TAB=<0..3>` selects the initial tab for debug screenshots.
  int _index = const int.fromEnvironment('TAB', defaultValue: 0);
  int _accountsRevision = 0;
  int _activityRevision = 0;
  String _accountsFilter = 'All';
  ActivityViewRequest _activityRequest = const ActivityViewRequest();

  // Push-to-talk: the mic button holds `_pttActive`; releasing flips
  // `_pttReleased` so the overlay stops recording and parses.
  bool _pttActive = false;
  bool _pttReleased = false;

  /// One scroll controller per tab, handed to the page through
  /// [PrimaryScrollController] so re-tapping the active tab can scroll it home.
  /// The pages live in an [IndexedStack], so these stay attached across
  /// switches — never recreate them per tab.
  final _scrollers = List.generate(4, (_) => ScrollController());

  @override
  void dispose() {
    for (final c in _scrollers) {
      c.dispose();
    }
    super.dispose();
  }

  void _go(int i) {
    // Re-tapping the tab you are already on scrolls that page back to the top,
    // the standard iOS gesture. `offset` asserts a single attached position, so
    // check the positions instead of reading it blind.
    if (i == _index) {
      final c = _scrollers[i];
      if (c.hasClients &&
          c.positions.length == 1 &&
          c.positions.first.pixels > 0) {
        c.animateTo(0,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic);
      }
      return;
    }
    setState(() => _index = i);
  }

  void _openAccounts([String filter = 'All']) => setState(() {
        _accountsFilter = filter;
        _accountsRevision++;
        _index = 1;
      });

  void _openActivity([ActivityViewRequest request = const ActivityViewRequest()]) =>
      setState(() {
        _activityRequest = request;
        _activityRevision++;
        _index = 3;
      });

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(
        onOpenAccounts: _openAccounts,
        onOpenCreditCards: () => _openAccounts('Credit cards'),
        onOpenStats: () => _go(2),
        onOpenActivity: _openActivity,
      ),
      AccountsScreen(
        key: ValueKey('accounts-$_accountsRevision'),
        initialFilter: _accountsFilter,
      ),
      StatisticsScreen(
        onOpenActivity: _openActivity,
        onOpenCreditCards: () => _openAccounts('Credit cards'),
      ),
      TransactionsScreen(
        key: ValueKey('activity-$_activityRevision'),
        request: _activityRequest,
      ),
    ];

    return Scaffold(
      backgroundColor: AppColors.canvas,
      extendBody: true,
      body: Stack(children: [
        IndexedStack(
          index: _index,
          children: [
            for (final (i, page) in pages.indexed)
              PrimaryScrollController(controller: _scrollers[i], child: page),
          ],
        ),
        if (_pttActive)
          PushToTalkPanel(
            released: _pttReleased,
            onClose: () =>
                setState(() => _pttActive = _pttReleased = false),
          ),
      ]),
      bottomNavigationBar: _BottomNav(
        index: _index,
        onTap: _go,
        // Context-relevant primary action: on the Accounts tab the "+" starts
        // account creation; everywhere else it adds a transaction.
        onAdd: () => context.push(_index == 1 ? '/onboarding' : '/add'),
        // Hold the mic to record over the current page; release to parse.
        // A panel that is already up may be mid-parse, so ignore re-presses
        // rather than re-arming a capture that has already finished.
        onVoiceStart: () => setState(() {
          if (_pttActive) return;
          _pttActive = true;
          _pttReleased = false;
        }),
        onVoiceEnd: () => setState(() {
          if (_pttActive) _pttReleased = true;
        }),
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav(
      {required this.index,
      required this.onTap,
      required this.onAdd,
      required this.onVoiceStart,
      required this.onVoiceEnd});
  final int index;
  final ValueChanged<int> onTap;
  final VoidCallback onAdd;
  final VoidCallback onVoiceStart;
  final VoidCallback onVoiceEnd;

  static const _tabs = [
    (0, 'Home', Icons.home_outlined, Icons.home),
    (1, 'Accounts', Icons.account_balance_wallet_outlined, Icons.account_balance_wallet),
    (2, 'Insights', Icons.pie_chart_outline, Icons.pie_chart),
    (3, 'Activity', Icons.receipt_long_outlined, Icons.receipt_long),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 88,
      padding: const EdgeInsets.fromLTRB(8, 9, 8, 0),
      decoration: BoxDecoration(
        color: AppColors.canvas.withValues(alpha: .92),
        border: const Border(top: BorderSide(color: AppColors.hairline)),
      ),
      child: Row(
        children: [
          _tab(_tabs[0]),
          _tab(_tabs[1]),
          _AddTab(
              onTap: onAdd,
              onVoiceStart: onVoiceStart,
              onVoiceEnd: onVoiceEnd),
          _tab(_tabs[2]),
          _tab(_tabs[3]),
        ],
      ),
    );
  }

  Widget _tab((int, String, IconData, IconData) t) {
    final selected = index == t.$1;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(t.$1),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 4),
          Icon(selected ? t.$4 : t.$3,
              size: 22, color: selected ? AppColors.green : const Color(0xFF9A9D94)),
          const SizedBox(height: 3),
          Text(t.$2,
              style: AppType.sans(9.5,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? AppColors.green : const Color(0xFF9A9D94))),
        ]),
      ),
    );
  }
}

class _AddTab extends StatelessWidget {
  const _AddTab(
      {required this.onTap,
      required this.onVoiceStart,
      required this.onVoiceEnd});
  final VoidCallback onTap;
  final VoidCallback onVoiceStart;
  final VoidCallback onVoiceEnd;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      // FittedBox scales the pill down to fit its nav slot on narrow devices,
      // so the two halves never overflow the Row regardless of screen width.
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.green,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                    color: AppColors.green.withValues(alpha: .3),
                    blurRadius: 10,
                    offset: const Offset(0, 3)),
              ],
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              // Two equal halves: manual add (+) left, voice (mic) right, split
              // by a hairline so the sizing reads as intentional.
              _half(icon: Icons.add, onTap: onTap),
              Container(width: 1, height: 20, color: const Color(0x33EAF3EC)),
              // Push-to-talk: pointer down starts recording, up/cancel stops.
              // Listener (not a tap recognizer) so a long hold still fires.
              Listener(
                onPointerDown: (_) => onVoiceStart(),
                onPointerUp: (_) => onVoiceEnd(),
                onPointerCancel: (_) => onVoiceEnd(),
                behavior: HitTestBehavior.opaque,
                child: const SizedBox(
                  width: 42,
                  height: 40,
                  child: Center(
                      child: Icon(Icons.mic,
                          size: 22, color: Color(0xFFEAF3EC))),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _half({required IconData icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        width: 42,
        height: 40,
        child: Center(child: Icon(icon, size: 22, color: const Color(0xFFEAF3EC))),
      ),
    );
  }
}
