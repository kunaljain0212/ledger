import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/analytics.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../widgets/async.dart';
import 'onboarding_gate.dart';

/// First screen of a new install: what Ledger is, one primary action.
/// Deliberately a single screen, not a carousel.
class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  @override
  void initState() {
    super.initState();
    ref
        .read(analyticsProvider)
        .log('onboarding_started', {'variant': kOnboardingVariant});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 20, Insets.xl, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight - 36),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Ledger',
                        style: AppType.serif(22, color: AppColors.green)),
                    const Spacer(),
                    const SizedBox(height: 28),
                    const _Preview(),
                    const SizedBox(height: 36),
                    Semantics(
                      header: true,
                      child: Text('Your money,\nfinally in focus.',
                          style: AppType.serif(38, height: 1.1)),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Track what comes in, what goes out, and what you own — '
                      'all in one place.',
                      style: AppType.sans(15,
                          height: 1.5, color: AppColors.textSecondary),
                    ),
                    const Spacer(),
                    const SizedBox(height: 32),
                    BusyButton(
                      label: 'Get started',
                      height: 52,
                      fontSize: 15,
                      onTap: () async => context.push('/sign-in', extra: true),
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: () => context.push('/sign-in', extra: false),
                      style: TextButton.styleFrom(
                          minimumSize: const Size.fromHeight(48)),
                      child: Text.rich(TextSpan(
                        style: AppType.sans(14, color: AppColors.textSecondary),
                        children: [
                          const TextSpan(text: 'Already have an account? '),
                          TextSpan(
                              text: 'Log in',
                              style: AppType.sans(14,
                                  weight: FontWeight.w600,
                                  color: AppColors.green)),
                        ],
                      )),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A wordless sketch of the dashboard — in, out, own — so the welcome screen
/// shows the product without inventing figures.
class _Preview extends StatelessWidget {
  const _Preview();

  @override
  Widget build(BuildContext context) {
    Widget bar(String label, double fill, Color color) => Row(children: [
          SizedBox(
            width: 44,
            child: Text(label,
                style: AppType.sans(11.5,
                    weight: FontWeight.w500,
                    color: AppColors.textOnInk.withValues(alpha: .6))),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fill,
                minHeight: 8,
                color: color,
                backgroundColor: AppColors.textOnInk.withValues(alpha: .08),
              ),
            ),
          ),
        ]);
    return ExcludeSemantics(
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 20),
        decoration: BoxDecoration(
          color: AppColors.inkCard,
          borderRadius: BorderRadius.circular(Radii.heroCard),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('THIS MONTH',
              style: AppType.sans(10.5,
                  weight: FontWeight.w500,
                  letterSpacing: .7,
                  color: AppColors.textOnInk.withValues(alpha: .5))),
          const SizedBox(height: 16),
          bar('In', .72, AppColors.greenOnInk),
          const SizedBox(height: 12),
          bar('Out', .48, AppColors.terracottaOnInk),
          const SizedBox(height: 12),
          bar('Own', .86, AppColors.textOnInk.withValues(alpha: .7)),
        ]),
      ),
    );
  }
}

/// Shown while the session or profile resolves. If it takes unusually long
/// (offline on a fresh device), says so and offers a way out.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen> {
  bool _slow = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('Ledger', style: AppType.serif(30, color: AppColors.green)),
              const SizedBox(height: 18),
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.green),
              ),
              if (_slow) ...[
                const SizedBox(height: 18),
                Text(
                  'Still loading your ledger. Check your connection — '
                  'it will continue on its own once you\'re back online.',
                  textAlign: TextAlign.center,
                  style: AppType.sans(13,
                      height: 1.5, color: AppColors.textSecondary),
                ),
                TextButton(
                  onPressed: () => ref.read(authServiceProvider).signOut(),
                  child: Text('Sign out',
                      style: AppType.sans(13.5,
                          weight: FontWeight.w600,
                          color: AppColors.textSecondary)),
                ),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}
