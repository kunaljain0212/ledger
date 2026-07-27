import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import 'lock_controller.dart';

/// Gates all financial data behind a system biometric prompt with a passcode
/// fallback. This is a **local** security layer, entirely separate from the
/// Firebase cloud identity that owns the data.
///
/// On first launch (no PIN set) it lets the user in and prompts to create a PIN
/// in Settings; once a PIN exists, biometric is attempted first, then the PIN
/// pad with temporary lockout after repeated failures.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key, required this.onUnlock});
  final VoidCallback onUnlock;

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  bool _showPad = false;
  String _entered = '';
  String? _error;
  bool _busy = false;
  bool _pinSet = false;
  bool _bioEnabled = false;
  String _bioLabel = 'Biometrics';
  static const _pinLength = 6;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _init());
  }

  Future<void> _init() async {
    final pinSvc = ref.read(pinServiceProvider);
    final bio = ref.read(biometricServiceProvider);
    final pinSet = await pinSvc.isPinSet();
    final bioEnabled = await ref.read(appLockPrefsProvider).biometricsEnabled() &&
        await bio.isAvailable() &&
        await bio.hasEnrolled();
    final bioLabel = bioEnabled ? await bio.label() : 'Biometrics';
    if (!mounted) return;
    setState(() {
      _pinSet = pinSet;
      _bioEnabled = bioEnabled;
      _bioLabel = bioLabel;
    });
    if (!pinSet && !bioEnabled) {
      // No app lock configured — admit. Enable it in More → App lock.
      ref.read(lockControllerProvider.notifier).unlock();
      widget.onUnlock();
      return;
    }
    if (bioEnabled) {
      await _attemptBiometric();
    } else {
      setState(() => _showPad = true);
    }
  }

  Future<void> _attemptBiometric() async {
    if (_busy || !_bioEnabled) return;
    setState(() => _busy = true);
    final ok = await ref.read(lockControllerProvider.notifier).tryBiometric();
    if (!mounted) return;
    if (ok) {
      widget.onUnlock();
    } else {
      setState(() {
        _busy = false;
        // With a PIN configured, fall back to the pad; with biometric-only
        // lock the user retries (the OS prompt offers the device passcode).
        _showPad = _pinSet;
      });
    }
  }

  Future<void> _tapDigit(String d) async {
    if (_entered.length >= _pinLength || _busy) return;
    setState(() {
      _entered += d;
      _error = null;
    });
    if (_entered.length == _pinLength) {
      await _submit();
    }
  }

  void _backspace() {
    if (_entered.isEmpty) return;
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  Future<void> _submit() async {
    setState(() => _busy = true);
    final ok = await ref.read(lockControllerProvider.notifier).tryPin(_entered);
    if (!mounted) return;
    if (ok) {
      widget.onUnlock();
      return;
    }
    final lockout = ref.read(lockControllerProvider).lockoutSeconds;
    setState(() {
      _busy = false;
      _entered = '';
      _error = lockout > 0
          ? 'Too many attempts · try again in ${lockout}s'
          : 'Incorrect passcode';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.lockBg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 72, 32, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: AppColors.green, borderRadius: BorderRadius.circular(13)),
                child: Text('L',
                    style: AppType.sans(19, weight: FontWeight.w700, color: const Color(0xFFEAF3EC))),
              ),
              const SizedBox(height: 26),
              Text('Ledger is locked', style: AppType.serif(40, color: AppColors.textOnInk)),
              const SizedBox(height: 12),
              SizedBox(
                width: 300,
                child: Text(
                  _showPad
                      ? 'Enter your passcode to view balances.'
                      : 'Unlock with $_bioLabel to view balances. Your data stays under a private identity on this device.',
                  style: AppType.sans(14,
                      height: 1.6, color: AppColors.textOnInk.withValues(alpha: .55)),
                ),
              ),
              const Spacer(),
              if (_showPad) _pinArea() else _biometricArea(),
              const SizedBox(height: 14),
              if (_bioEnabled)
                Text(
                  '$_bioLabel is performed by your device. Ledger never receives or stores biometric data.',
                  textAlign: TextAlign.center,
                  style: AppType.sans(11.5,
                      height: 1.5, color: AppColors.textOnInk.withValues(alpha: .35)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _biometricArea() {
    return Column(children: [
      if (_bioEnabled)
        _PrimaryButton(
          label: _busy ? 'Authenticating…' : 'Unlock with $_bioLabel',
          icon: _bioIcon,
          onTap: _busy ? null : _attemptBiometric,
        ),
      if (_pinSet) ...[
        const SizedBox(height: 14),
        _OutlineButton(
            label: 'Use passcode instead',
            onTap: () => setState(() => _showPad = true)),
      ],
    ]);
  }

  IconData get _bioIcon => _bioLabel == 'Touch ID' || _bioLabel == 'Fingerprint'
      ? Icons.fingerprint
      : Icons.face_retouching_natural;

  Widget _pinArea() {
    return Column(children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < _pinLength; i++)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 7),
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < _entered.length
                    ? AppColors.textOnInk
                    : Colors.transparent,
                border: Border.all(color: AppColors.textOnInk.withValues(alpha: .4), width: 1.5),
              ),
            ),
        ],
      ),
      SizedBox(
        height: 22,
        child: _error == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!,
                    style: AppType.sans(12.5, color: AppColors.terracottaOnInk)),
              ),
      ),
      const SizedBox(height: 8),
      _PinPad(
          onDigit: _tapDigit,
          onBackspace: _backspace,
          onBiometric: _bioEnabled ? _attemptBiometric : null,
          biometricIcon: _bioIcon),
    ]);
  }
}

class _PinPad extends StatelessWidget {
  const _PinPad(
      {required this.onDigit,
      required this.onBackspace,
      required this.onBiometric,
      required this.biometricIcon});
  final void Function(String) onDigit;
  final VoidCallback onBackspace;
  final VoidCallback? onBiometric;
  final IconData biometricIcon;

  @override
  Widget build(BuildContext context) {
    Widget key(String label, {VoidCallback? onTap, Widget? child}) => Expanded(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: AspectRatio(
              aspectRatio: 1.6,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: onTap ?? (label.isEmpty ? null : () => onDigit(label)),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: label.isEmpty && child == null
                        ? Colors.transparent
                        : AppColors.textOnInk.withValues(alpha: .06),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: child ??
                      Text(label,
                          style: AppType.sans(22,
                              weight: FontWeight.w500, color: AppColors.textOnInk)),
                ),
              ),
            ),
          ),
        );

    return Column(children: [
      for (final row in const [
        ['1', '2', '3'],
        ['4', '5', '6'],
        ['7', '8', '9'],
      ])
        Row(children: [for (final d in row) key(d)]),
      Row(children: [
        if (onBiometric != null)
          key('',
              onTap: onBiometric,
              child: Icon(biometricIcon, color: AppColors.textOnInk))
        else
          key(''),
        key('0'),
        key('', onTap: onBackspace, child: const Icon(Icons.backspace_outlined, color: AppColors.textOnInk, size: 22)),
      ]),
    ]);
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.label, required this.icon, required this.onTap});
  final String label;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 52,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: AppColors.green, borderRadius: BorderRadius.circular(14)),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 18, color: const Color(0xFFEAF3EC)),
          const SizedBox(width: 9),
          Text(label,
              style: AppType.sans(15, weight: FontWeight.w600, color: const Color(0xFFEAF3EC))),
        ]),
      ),
    );
  }
}

class _OutlineButton extends StatelessWidget {
  const _OutlineButton({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.textOnInk.withValues(alpha: .18)),
        ),
        child: Text(label,
            style: AppType.sans(14,
                weight: FontWeight.w500, color: AppColors.textOnInk.withValues(alpha: .8))),
      ),
    );
  }
}
