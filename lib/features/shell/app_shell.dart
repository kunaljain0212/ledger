import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import '../accounts/accounts_screen.dart';
import '../home/home_screen.dart';
import '../statistics/statistics_screen.dart';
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

  void _go(int i) => setState(() => _index = i);

  @override
  Widget build(BuildContext context) {
    final pages = [
      HomeScreen(
        onOpenAccounts: () => _go(1),
        onOpenStats: () => _go(2),
        onOpenActivity: () => _go(3),
      ),
      const AccountsScreen(),
      const StatisticsScreen(),
      const TransactionsScreen(),
    ];

    return Scaffold(
      backgroundColor: AppColors.canvas,
      extendBody: true,
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: _BottomNav(
        index: _index,
        onTap: _go,
        onAdd: () => context.push('/add'),
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.index, required this.onTap, required this.onAdd});
  final int index;
  final ValueChanged<int> onTap;
  final VoidCallback onAdd;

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
          _AddTab(onTap: onAdd),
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
  const _AddTab({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Center(
          child: Container(
            width: 50,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.green,
              borderRadius: BorderRadius.circular(13),
              boxShadow: [
                BoxShadow(
                    color: AppColors.green.withValues(alpha: .3),
                    blurRadius: 10,
                    offset: const Offset(0, 3)),
              ],
            ),
            child: const Icon(Icons.add, size: 24, color: Color(0xFFEAF3EC)),
          ),
        ),
      ),
    );
  }
}
