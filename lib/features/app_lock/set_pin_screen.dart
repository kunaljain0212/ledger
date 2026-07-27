import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_typography.dart';
import 'lock_controller.dart';

/// The stages of setting or changing the passcode.
enum _Stage { verifyCurrent, enterNew, confirmNew }

/// Sets or changes the on-device passcode. If a PIN already exists, the user
/// must enter it first; then they choose a new 6-digit code and re-enter it to
/// confirm. The new verifier is stored through [PinService.setPin] (Argon2id,
/// never the raw PIN). Purely local — unrelated to the Firebase cloud identity.
class SetPinScreen extends ConsumerStatefulWidget {
  const SetPinScreen({super.key});

  @override
  ConsumerState<SetPinScreen> createState() => _SetPinScreenState();
}

class _SetPinScreenState extends ConsumerState<SetPinScreen> {
  static const _pinLength = 6;

  _Stage _stage = _Stage.enterNew;
  String _entered = '';
  String _firstEntry = '';
  String? _error;
  bool _busy = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final pinSet = await ref.read(pinServiceProvider).isPinSet();
    if (!mounted) return;
    setState(() {
      _stage = pinSet ? _Stage.verifyCurrent : _Stage.enterNew;
      _ready = true;
    });
  }

  String get _title => switch (_stage) {
        _Stage.verifyCurrent => 'Enter current passcode',
        _Stage.enterNew => 'Choose a new passcode',
        _Stage.confirmNew => 'Confirm your passcode',
      };

  String get _subtitle => switch (_stage) {
        _Stage.verifyCurrent => 'Confirm it\'s you before changing the passcode.',
        _Stage.enterNew => 'Pick a 6-digit code you\'ll remember. It unlocks the app on this device.',
        _Stage.confirmNew => 'Re-enter the same 6 digits to confirm.',
      };

  Future<void> _tapDigit(String d) async {
    if (_entered.length >= _pinLength || _busy) return;
    setState(() {
      _entered += d;
      _error = null;
    });
    if (_entered.length == _pinLength) await _submit();
  }

  void _backspace() {
    if (_entered.isEmpty || _busy) return;
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  Future<void> _submit() async {
    final pinSvc = ref.read(pinServiceProvider);
    setState(() => _busy = true);

    switch (_stage) {
      case _Stage.verifyCurrent:
        final remaining = await pinSvc.lockoutRemaining();
        if (remaining > 0) {
          _fail('Too many attempts · try again in ${remaining}s');
          return;
        }
        final ok = await pinSvc.verifyPin(_entered);
        if (!mounted) return;
        if (ok) {
          setState(() {
            _stage = _Stage.enterNew;
            _entered = '';
            _error = null;
            _busy = false;
          });
        } else {
          final lockout = await pinSvc.lockoutRemaining();
          _fail(lockout > 0
              ? 'Too many attempts · try again in ${lockout}s'
              : 'Incorrect passcode');
        }
      case _Stage.enterNew:
        setState(() {
          _firstEntry = _entered;
          _stage = _Stage.confirmNew;
          _entered = '';
          _error = null;
          _busy = false;
        });
      case _Stage.confirmNew:
        if (_entered != _firstEntry) {
          setState(() {
            _stage = _Stage.enterNew;
            _firstEntry = '';
            _entered = '';
            _busy = false;
            _error = 'Those didn\'t match — try again';
          });
          return;
        }
        try {
          await pinSvc.setPin(_entered);
          if (!mounted) return;
          _close();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Passcode updated',
                  style: AppType.sans(13, color: AppColors.textOnInk)),
              backgroundColor: AppColors.inkCard,
              behavior: SnackBarBehavior.floating,
            ),
          );
        } catch (_) {
          _fail('Couldn\'t save the passcode — try again');
        }
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _entered = '';
      _busy = false;
      _error = message;
    });
  }

  void _close() {
    if (GoRouter.of(context).canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.lockBg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 20, 32, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: _close,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.close, size: 20, color: AppColors.textOnInk.withValues(alpha: .8)),
                  const SizedBox(width: 6),
                  Text('Cancel',
                      style: AppType.sans(14,
                          weight: FontWeight.w500,
                          color: AppColors.textOnInk.withValues(alpha: .8))),
                ]),
              ),
              const SizedBox(height: 44),
              if (_ready) ...[
                Text(_title, style: AppType.serif(34, color: AppColors.textOnInk)),
                const SizedBox(height: 12),
                SizedBox(
                  width: 300,
                  child: Text(_subtitle,
                      style: AppType.sans(14,
                          height: 1.6, color: AppColors.textOnInk.withValues(alpha: .55))),
                ),
              ],
              const Spacer(),
              if (_ready) ...[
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
                          color: i < _entered.length ? AppColors.textOnInk : Colors.transparent,
                          border: Border.all(
                              color: AppColors.textOnInk.withValues(alpha: .4), width: 1.5),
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
                _PinPad(onDigit: _tapDigit, onBackspace: _backspace),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Digit pad matching the lock screen (no biometric key — this is a set flow).
class _PinPad extends StatelessWidget {
  const _PinPad({required this.onDigit, required this.onBackspace});
  final void Function(String) onDigit;
  final VoidCallback onBackspace;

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
        key(''),
        key('0'),
        key('', onTap: onBackspace, child: const Icon(Icons.backspace_outlined, color: AppColors.textOnInk, size: 22)),
      ]),
    ]);
  }
}
