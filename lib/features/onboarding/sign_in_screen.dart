import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/analytics.dart';
import '../../data/firestore/firebase_providers.dart';
import '../auth/auth_service.dart';
import 'onboarding_gate.dart';

/// Create an account or log in — Google first, email+password as the
/// alternative. On success the onboarding gate moves on by itself (setup for a
/// new user, the dashboard for a returning one); this screen never navigates.
///
/// Re-signing in with the same Google or email account always lands on the
/// same Firebase uid, so a returning user gets their existing ledger back and
/// no duplicate profile is created (the seeder is idempotent per uid).
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.createAccount = true});

  /// Opens in "create account" mode; false opens in "log in" mode.
  final bool createAccount;

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  late bool _create = widget.createAccount;
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _showPassword = false;

  /// Which action is in flight ('google' / 'email' / 'reset'); blocks others.
  String? _busy;

  /// Persistent message above the form (errors, or the reset confirmation).
  String? _message;
  bool _messageIsError = true;
  String? _emailError;
  String? _passwordError;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Analytics get _analytics => ref.read(analyticsProvider);

  Map<String, Object> _params(String method, [Map<String, Object>? extra]) => {
        'method': method,
        'mode': _create ? 'signup' : 'login',
        'variant': kOnboardingVariant,
        ...?extra,
      };

  void _showError(String message) => setState(() {
        _message = message;
        _messageIsError = true;
      });

  /// Runs one auth action with busy state and error copy. Cancelling the
  /// Google sheet is not an error — it just returns the user to the screen.
  Future<void> _run(String method, Future<UserCredential> Function() action) async {
    if (_busy != null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = method;
      _message = null;
    });
    _analytics.log('signup_started', _params(method));
    try {
      final cred = await action();
      _analytics.log('signup_completed', _params(method, {
        'is_new_user': (cred.additionalUserInfo?.isNewUser ?? false) ? 1 : 0,
      }));
    } on FirebaseAuthException catch (e) {
      _analytics.log('signup_failed', _params(method, {'error_code': e.code}));
      if (!mounted) return;
      if (!isAuthCancel(e)) _showError(describeAuthError(e));
    } catch (_) {
      _analytics.log('signup_failed', _params(method, {'error_code': 'unknown'}));
      if (mounted) _showError('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _google() =>
      _run('google', () => ref.read(authServiceProvider).signInWithGoogle());

  bool _validEmail(String email) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email);

  Future<void> _submitEmail() async {
    final email = _email.text.trim();
    final password = _password.text;
    setState(() {
      _emailError = _validEmail(email) ? null : 'Enter a valid email address.';
      _passwordError = password.isEmpty
          ? 'Enter your password.'
          : (_create && password.length < 6)
              ? 'Use at least 6 characters.'
              : null;
    });
    if (_emailError != null || _passwordError != null) return;

    await _run('email', () async {
      final auth = ref.read(authServiceProvider);
      if (!_create) return auth.signInWithEmail(email, password);
      try {
        return await auth.registerWithEmail(email, password);
      } on FirebaseAuthException catch (e) {
        if (e.code != 'email-already-in-use') rethrow;
        // Already registered: if the password matches it is the same person,
        // so just log them in. Otherwise switch to log-in mode and say why.
        try {
          return await auth.signInWithEmail(email, password);
        } on FirebaseAuthException catch (signInError) {
          if (signInError.code == 'network-request-failed' ||
              signInError.code == 'too-many-requests') {
            rethrow;
          }
          if (mounted) setState(() => _create = false);
          throw FirebaseAuthException(
              code: 'email-already-in-use',
              message: 'An account already exists for that email.');
        }
      }
    });
  }

  Future<void> _resetPassword() async {
    final email = _email.text.trim();
    if (!_validEmail(email)) {
      setState(() => _emailError = 'Enter your email first, then tap reset.');
      return;
    }
    if (_busy != null) return;
    setState(() {
      _busy = 'reset';
      _message = null;
    });
    try {
      await ref.read(authServiceProvider).sendPasswordReset(email);
      if (mounted) {
        setState(() {
          _message = 'If an account exists for $email, a reset link is on its way.';
          _messageIsError = false;
        });
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) _showError(describeAuthError(e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.canvas,
        leading: BackButton(color: AppColors.textPrimary),
      ),
      body: SafeArea(
        top: false,
        child: AutofillGroup(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 4, Insets.xl, 32),
            children: [
              Semantics(
                header: true,
                child: Text(_create ? 'Create your account' : 'Welcome back',
                    style: AppType.serif(32, height: 1.15)),
              ),
              const SizedBox(height: 10),
              Text(
                _create
                    ? 'Your account helps keep your financial data available '
                        'when you sign in again — after a reinstall or on a '
                        'new phone.'
                    : 'Sign in with the same account you used before to get '
                        'back to your ledger.',
                style: AppType.sans(14, height: 1.5, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 24),
              if (_message != null) ...[
                _Banner(message: _message!, error: _messageIsError),
                const SizedBox(height: 14),
              ],
              _PrimaryButton(
                label: 'Continue with Google',
                busy: _busy == 'google',
                enabled: _busy == null,
                color: AppColors.inkCard,
                onTap: _google,
              ),
              const SizedBox(height: 20),
              Row(children: [
                const Expanded(child: Divider(color: AppColors.hairline)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text('OR WITH EMAIL', style: AppType.overline),
                ),
                const Expanded(child: Divider(color: AppColors.hairline)),
              ]),
              const SizedBox(height: 16),
              _Field(
                controller: _email,
                label: 'Email',
                hint: 'you@example.com',
                error: _emailError,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                textInputAction: TextInputAction.next,
                onSubmitted: (_) => _passwordFocus.requestFocus(),
                onChanged: (_) {
                  if (_emailError != null) setState(() => _emailError = null);
                },
              ),
              const SizedBox(height: 12),
              _Field(
                controller: _password,
                focusNode: _passwordFocus,
                label: 'Password',
                hint: _create ? 'At least 6 characters' : 'Your password',
                error: _passwordError,
                obscure: !_showPassword,
                autofillHints: [
                  _create ? AutofillHints.newPassword : AutofillHints.password
                ],
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submitEmail(),
                onChanged: (_) {
                  if (_passwordError != null) setState(() => _passwordError = null);
                },
                suffix: IconButton(
                  tooltip: _showPassword ? 'Hide password' : 'Show password',
                  icon: Icon(
                      _showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                      size: 20,
                      color: AppColors.textTertiary),
                  onPressed: () => setState(() => _showPassword = !_showPassword),
                ),
              ),
              if (!_create)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: _busy == null ? _resetPassword : null,
                    child: Text('Forgot password?',
                        style: AppType.sans(13,
                            weight: FontWeight.w600, color: AppColors.green)),
                  ),
                )
              else
                const SizedBox(height: 16),
              _PrimaryButton(
                label: _create ? 'Create account' : 'Log in',
                busy: _busy == 'email',
                enabled: _busy == null,
                color: AppColors.green,
                onTap: _submitEmail,
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: _busy == null
                    ? () => setState(() {
                          _create = !_create;
                          _message = null;
                          _passwordError = null;
                        })
                    : null,
                style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                child: Text.rich(TextSpan(
                  style: AppType.sans(13.5, color: AppColors.textSecondary),
                  children: [
                    TextSpan(
                        text: _create
                            ? 'Already have an account? '
                            : 'New to Ledger? '),
                    TextSpan(
                        text: _create ? 'Log in' : 'Create an account',
                        style: AppType.sans(13.5,
                            weight: FontWeight.w600, color: AppColors.green)),
                  ],
                )),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.message, required this.error});
  final String message;
  final bool error;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: error ? AppColors.terracottaTintBg : AppColors.greenTintBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(error ? Icons.error_outline : Icons.check_circle_outline,
              size: 18, color: error ? AppColors.terracotta : AppColors.green),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message,
                style: AppType.sans(13,
                    height: 1.45,
                    color: error ? AppColors.terracottaText : AppColors.greenTintFg)),
          ),
        ]),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.busy,
    required this.enabled,
    required this.color,
    required this.onTap,
  });
  final String label;
  final bool busy;
  final bool enabled;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: FilledButton(
        onPressed: enabled ? onTap : null,
        style: FilledButton.styleFrom(
          backgroundColor: color,
          disabledBackgroundColor: color.withValues(alpha: busy ? 1 : .45),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Radii.button)),
        ),
        child: busy
            ? Semantics(
                label: '$label, in progress',
                child: const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.textOnInk),
                ),
              )
            : Text(label,
                style: AppType.sans(15,
                    weight: FontWeight.w600, color: AppColors.textOnInk)),
      ),
    );
  }
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.label,
    required this.hint,
    this.focusNode,
    this.error,
    this.obscure = false,
    this.keyboardType,
    this.autofillHints,
    this.textInputAction,
    this.onSubmitted,
    this.onChanged,
    this.suffix,
  });
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String label;
  final String hint;
  final String? error;
  final bool obscure;
  final TextInputType? keyboardType;
  final Iterable<String>? autofillHints;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      obscureText: obscure,
      keyboardType: keyboardType,
      autofillHints: autofillHints,
      textInputAction: textInputAction,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      autocorrect: false,
      enableSuggestions: false,
      style: AppType.sans(15),
      cursorColor: AppColors.green,
      decoration: InputDecoration(
        labelText: label,
        labelStyle: AppType.sans(13.5, color: AppColors.textTertiary),
        floatingLabelStyle: AppType.sans(13, color: AppColors.green),
        hintText: hint,
        hintStyle: AppType.sans(14, color: AppColors.textQuaternary),
        errorText: error,
        errorStyle: AppType.sans(12, color: AppColors.terracottaText),
        filled: true,
        fillColor: AppColors.surface,
        suffixIcon: suffix,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: BorderSide(color: AppColors.hairlineStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: BorderSide(color: AppColors.hairlineStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: const BorderSide(color: AppColors.green, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: const BorderSide(color: AppColors.terracotta),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.field),
          borderSide: const BorderSide(color: AppColors.terracotta, width: 1.5),
        ),
      ),
    );
  }
}
