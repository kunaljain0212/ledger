import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../widgets/common.dart';
import 'lock_controller.dart';

/// App-lock settings: turn the passcode on/off, change it, and toggle
/// biometric unlock. Everything here is device-local (PIN verifier and the
/// biometric preference live in secure storage) — none of it is synced.
class AppLockSettingsScreen extends ConsumerStatefulWidget {
  const AppLockSettingsScreen({super.key});

  @override
  ConsumerState<AppLockSettingsScreen> createState() =>
      _AppLockSettingsScreenState();
}

class _AppLockSettingsScreenState extends ConsumerState<AppLockSettingsScreen> {
  bool _loaded = false;
  bool _pinSet = false;
  bool _bioAvailable = false;
  bool _bioEnabled = false;
  String _bioLabel = 'Biometrics';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final pinSvc = ref.read(pinServiceProvider);
    final bio = ref.read(biometricServiceProvider);
    final prefs = ref.read(appLockPrefsProvider);
    final pinSet = await pinSvc.isPinSet();
    final available = await bio.isAvailable() && await bio.hasEnrolled();
    final enabled = await prefs.biometricsEnabled();
    final label = await bio.label();
    if (!mounted) return;
    setState(() {
      _loaded = true;
      _pinSet = pinSet;
      _bioAvailable = available;
      _bioEnabled = enabled;
      _bioLabel = label;
    });
  }

  Future<void> _afterChange() async {
    await ref.read(lockControllerProvider.notifier).refreshLockConfigured();
    ref.invalidate(appLockStatusProvider);
    await _refresh();
  }

  Future<void> _setPasscode() async {
    await context.push('/set-passcode');
    await _afterChange();
  }

  Future<void> _turnOffPasscode() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('Turn off passcode?',
            style: AppType.sans(16, weight: FontWeight.w600)),
        content: Text(
          'Anyone with this device will be able to open Ledger and see your balances.',
          style: AppType.sans(13, height: 1.5, color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Keep passcode',
                style: AppType.sans(13.5, weight: FontWeight.w600)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Turn off',
                style: AppType.sans(13.5,
                    weight: FontWeight.w600, color: AppColors.terracotta)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(pinServiceProvider).clear();
    await _afterChange();
  }

  Future<void> _toggleBiometrics(bool value) async {
    await ref.read(appLockPrefsProvider).setBiometricsEnabled(value);
    await _afterChange();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.canvas,
        title: Text('App lock', style: AppType.sans(16, weight: FontWeight.w600)),
        leading: BackButton(color: AppColors.textPrimary),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator(color: AppColors.green))
          : ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 32),
              children: [
                SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    _row(
                      'Passcode',
                      value: _pinSet ? 'On' : 'Off',
                      sub: _pinSet
                          ? 'A 6-digit code unlocks Ledger on this device'
                          : 'Set a 6-digit code to protect your balances',
                      onTap: _pinSet ? null : _setPasscode,
                    ),
                    if (_pinSet) ...[
                      const Divider(),
                      _row('Change passcode', onTap: _setPasscode),
                      const Divider(),
                      _row('Turn off passcode',
                          destructive: true, onTap: _turnOffPasscode),
                    ],
                  ]),
                ),
                const SizedBox(height: 16),
                SurfaceCard(
                  clip: true,
                  padding: EdgeInsets.zero,
                  child: Column(children: [
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      child: Row(children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Unlock with $_bioLabel',
                                  style: AppType.sans(13.5,
                                      weight: FontWeight.w500)),
                              const SizedBox(height: 2),
                              Text(
                                _bioAvailable
                                    ? 'Handled by your device — Ledger never sees biometric data'
                                    : 'Not available: no biometrics enrolled on this device',
                                style: AppType.rowMeta,
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: _bioAvailable && _bioEnabled,
                          activeTrackColor: AppColors.green,
                          onChanged: _bioAvailable ? _toggleBiometrics : null,
                        ),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 16),
                Text(
                  'App lock protects access to Ledger on this device. It is separate from the identity that owns your data and does not encrypt it.',
                  style: AppType.sans(11,
                      height: 1.5, color: AppColors.textTertiary),
                ),
              ],
            ),
    );
  }

  Widget _row(String label,
      {String value = '',
      String sub = '',
      bool destructive = false,
      VoidCallback? onTap}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style: AppType.sans(13.5,
                      weight: FontWeight.w500,
                      color: destructive
                          ? AppColors.terracotta
                          : AppColors.textPrimary)),
              if (sub.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(sub, style: AppType.rowMeta),
              ],
            ]),
          ),
          if (value.isNotEmpty)
            Text(value,
                style: AppType.sans(12.5,
                    weight: FontWeight.w500, color: AppColors.textTertiary)),
          if (onTap != null) ...[
            const SizedBox(width: 7),
            const Icon(Icons.chevron_right,
                size: 15, color: AppColors.textQuaternary),
          ],
        ]),
      ),
    );
  }
}
