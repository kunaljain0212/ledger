import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/ledger_data.dart';
import '../../data/providers.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';

/// Account & backup: links the device-bound anonymous identity to a permanent
/// provider (Google via the provider web flow, or email+password) so the
/// ledger survives reinstall and device changes (ADR-0001).
///
/// Distinct from the app lock, which only gates opening the app on this device
/// and can never restore cloud ownership.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();

  /// Non-null while a network action runs; names the action so only its own
  /// button shows a spinner.
  String? _busy;

  /// Inline validation messages, cleared as soon as the field is edited.
  String? _emailError;
  String? _passwordError;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(message, style: AppType.sans(13, color: AppColors.textOnInk)),
        backgroundColor: error ? AppColors.terracotta : AppColors.inkCard,
        behavior: SnackBarBehavior.floating,
      ));
  }

  /// Wraps a network action with busy state + error snacks. [onInUse] handles
  /// the credential/email-already-in-use family (that identity already owns
  /// another ledger).
  Future<void> _run(
    String tag,
    Future<void> Function() action, {
    Future<void> Function(FirebaseAuthException e)? onInUse,
  }) async {
    if (_busy != null) return;
    setState(() => _busy = tag);
    try {
      await action();
    } on FirebaseAuthException catch (e) {
      const inUse = {
        'credential-already-in-use',
        'email-already-in-use',
        'account-exists-with-different-credential',
      };
      if (inUse.contains(e.code) && onInUse != null) {
        await onInUse(e);
      } else {
        _snack(_describeAuthError(e), error: true);
      }
    } catch (e) {
      _snack('Something went wrong: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// The moment the uid changes (sign-out, or signing in to another account),
  /// the old uid's data must not linger on screen while the new user's
  /// Firestore streams spin up.
  void _resetLocalLedger() {
    ref.read(ledgerDataProvider.notifier).set(LedgerData.empty());
  }

  Future<void> _linkGoogle() => _run('google', () async {
        final cred = await ref.read(authServiceProvider).linkWithGoogle();
        _snack('Backed up — your ledger is now tied to '
            '${cred.user?.email ?? 'your Google account'}.');
      }, onInUse: (e) async {
        final proceed = await _confirmSwitch(
            'That Google account already has its own ledger. Signing in to it '
            'will switch this app to that ledger — the data currently on this '
            'device stays behind under the old identity and will no longer be '
            'visible here.');
        if (proceed != true) return;
        // Runs while _busy is still set by the outer _run — do NOT re-enter
        // _run here (its busy guard would make this a silent no-op).
        final auth = ref.read(authServiceProvider);
        // Reuse the credential from the failed link when available to skip a
        // second web round-trip; otherwise run the provider flow again.
        final pending = e.credential;
        final cred = pending != null
            ? await ref.read(firebaseAuthProvider).signInWithCredential(pending)
            : await auth.signInWithGoogle();
        _resetLocalLedger();
        _snack('Signed in as ${cred.user?.email ?? 'your Google account'}. '
            'Loading that ledger…');
      });

  Future<void> _linkEmail() => _run('email', () async {
        final email = _email.text.trim();
        final password = _password.text;
        _emailError = null;
        _passwordError = null;
        if (email.isEmpty || !email.contains('@')) {
          _emailError = 'Enter a valid email address.';
          return;
        }
        if (password.length < 6) {
          _passwordError = 'Password must be at least 6 characters.';
          return;
        }
        final cred =
            await ref.read(authServiceProvider).linkWithEmail(email, password);
        _snack('Backed up — your ledger is now tied to '
            '${cred.user?.email ?? email}.');
      }, onInUse: (e) async {
        final email = _email.text.trim();
        final proceed = await _confirmSwitch(
            '$email already has its own ledger. Signing in to it will switch '
            'this app to that ledger — the data currently on this device stays '
            'behind under the old identity and will no longer be visible here.');
        if (proceed != true) return;
        // Runs while _busy is still set by the outer _run — do NOT re-enter
        // _run here (its busy guard would make this a silent no-op).
        await ref
            .read(authServiceProvider)
            .signInWithEmail(email, _password.text);
        _resetLocalLedger();
        _snack('Signed in as $email. Loading that ledger…');
      });

  Future<bool?> _confirmSwitch(String message) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('Sign in to that account instead?',
            style: AppType.sans(16, weight: FontWeight.w600)),
        content: Text(message,
            style: AppType.sans(13, height: 1.5, color: AppColors.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel',
                style: AppType.sans(13.5, weight: FontWeight.w600)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Sign in & switch',
                style: AppType.sans(13.5,
                    weight: FontWeight.w600, color: AppColors.terracotta)),
          ),
        ],
      ),
    );
  }

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: Text('Sign out?', style: AppType.sans(16, weight: FontWeight.w600)),
        content: Text(
          'Your ledger stays safely backed up to your account, but this app '
          'will start over with a fresh, empty ledger until you sign in again.',
          style: AppType.sans(13, height: 1.5, color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Stay signed in',
                style: AppType.sans(13.5, weight: FontWeight.w600)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Sign out',
                style: AppType.sans(13.5,
                    weight: FontWeight.w600, color: AppColors.terracotta)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _run('signout', () async {
      await ref.read(authServiceProvider).signOutToAnonymous();
      _resetLocalLedger();
      _snack('Signed out. This device now has a fresh, empty ledger.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final userAsync = ref.watch(currentUserProvider);
    final user = userAsync.valueOrNull;
    final linked = user != null && !user.isAnonymous;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.canvas,
        title: Text('Account', style: AppType.sans(16, weight: FontWeight.w600)),
        leading: BackButton(color: AppColors.textPrimary),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 32),
        // Until the identity is known, neither the "back up" nor the "backed
        // up" copy is true — shimmer the page shape instead of guessing.
        children: userAsync.isLoading
            ? _loadingChildren()
            : (linked ? _linkedChildren(user) : _anonymousChildren()),
      ),
    );
  }

  List<Widget> _loadingChildren() => const [
        ShimmerBox(width: 200, height: 28),
        SizedBox(height: 14),
        ShimmerBox(width: double.infinity, height: 96, radius: 14),
        SizedBox(height: 16),
        ShimmerBox(width: double.infinity, height: 46, radius: 12),
        SizedBox(height: 18),
        ShimmerBox(width: double.infinity, height: 150, radius: Radii.card),
      ];

  // ── Anonymous state ───────────────────────────────────────────────────────

  List<Widget> _anonymousChildren() {
    final busyGoogle = _busy == 'google';
    final busyEmail = _busy == 'email';
    return [
      Text('Back up your ledger', style: AppType.serif(28)),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.amberTintBg,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 16, color: AppColors.amber),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Right now your ledger belongs to an anonymous identity that '
                'exists only on this device. If you delete the app, reset the '
                'phone, or lose it, this data cannot be recovered — the app '
                'lock and Face ID cannot bring it back. Linking an account '
                'keeps everything and lets you restore it anywhere.',
                style: AppType.sans(11.5, height: 1.5, color: AppColors.amberText),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      SizedBox(
        height: 46,
        child: FilledButton(
          onPressed: _busy == null ? _linkGoogle : null,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.inkCard,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: busyGoogle
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.textOnInk),
                )
              : Text('Continue with Google',
                  style: AppType.sans(14,
                      weight: FontWeight.w600, color: AppColors.textOnInk)),
        ),
      ),
      const SizedBox(height: 18),
      Row(children: [
        const Expanded(child: Divider(color: AppColors.hairline)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Text('OR USE EMAIL', style: AppType.overline),
        ),
        const Expanded(child: Divider(color: AppColors.hairline)),
      ]),
      const SizedBox(height: 14),
      SurfaceCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _field(_email, 'Email',
                hint: 'you@example.com',
                keyboardType: TextInputType.emailAddress,
                error: _emailError,
                onChanged: (_) {
                  if (_emailError != null) setState(() => _emailError = null);
                }),
            const SizedBox(height: 10),
            _field(_password, 'Password',
                hint: 'At least 6 characters',
                obscure: true,
                error: _passwordError,
                onChanged: (_) {
                  if (_passwordError != null) setState(() => _passwordError = null);
                }),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: FilledButton(
                onPressed: _busy == null ? _linkEmail : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.green,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: busyEmail
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: AppColors.textOnInk),
                      )
                    : Text('Back up with email',
                        style: AppType.sans(14,
                            weight: FontWeight.w600,
                            color: AppColors.textOnInk)),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'New email creates your backup. If this email already has a '
              'ledger, you\'ll be offered to sign in to it instead.',
              style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      Text(
        'Linking keeps every account, transaction and setting — nothing moves '
        'or changes. It simply attaches a way to sign back in.',
        style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
      ),
    ];
  }

  Widget _field(TextEditingController controller, String label,
      {String hint = '',
      bool obscure = false,
      TextInputType? keyboardType,
      String? error,
      ValueChanged<String>? onChanged}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label.toUpperCase(),
            style: error == null
                ? AppType.overline
                : AppType.overline.copyWith(color: AppColors.terracottaText)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          keyboardType: keyboardType,
          onChanged: onChanged,
          autocorrect: false,
          enableSuggestions: !obscure,
          style: AppType.sans(14),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: AppType.sans(13, color: AppColors.textQuaternary),
            isDense: true,
            filled: true,
            fillColor: AppColors.fill,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 4),
          Text(error,
              style: AppType.sans(11, height: 1.3, color: AppColors.terracottaText)),
        ],
      ],
    );
  }

  // ── Linked state ──────────────────────────────────────────────────────────

  List<Widget> _linkedChildren(User user) {
    final providerIds = user.providerData.map((p) => p.providerId).toSet();
    final providerLabel = [
      if (providerIds.contains('google.com')) 'Google',
      if (providerIds.contains('password')) 'Email & password',
    ].join(' · ');
    final email = user.email ??
        user.providerData
            .map((p) => p.email)
            .where((e) => e != null && e.isNotEmpty)
            .firstOrNull;

    return [
      Text('Backed up', style: AppType.serif(28)),
      const SizedBox(height: 10),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.greenTintBg,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.check_circle_outline,
                size: 16, color: AppColors.green),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Your ledger is tied to this account. Reinstalling the app or '
                'moving to a new phone, sign in with the same account and '
                'everything comes back.',
                style:
                    AppType.sans(11.5, height: 1.5, color: AppColors.greenTintFg),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      SurfaceCard(
        clip: true,
        padding: EdgeInsets.zero,
        child: Column(children: [
          _infoRow('Signed in with', providerLabel.isEmpty ? '—' : providerLabel),
          const Divider(height: 1, thickness: 1, color: AppColors.hairline),
          _infoRow('Email', email ?? '—'),
        ]),
      ),
      const SizedBox(height: 16),
      SurfaceCard(
        clip: true,
        padding: EdgeInsets.zero,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _busy == null ? _signOut : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(children: [
              Expanded(
                child: Text('Sign out',
                    style: AppType.sans(13.5,
                        weight: FontWeight.w500, color: AppColors.terracotta)),
              ),
              if (_busy == 'signout')
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: AppColors.terracotta),
                ),
            ]),
          ),
        ),
      ),
      const SizedBox(height: 16),
      Text(
        'Signing out leaves this backup untouched; the app continues with a '
        'fresh, empty ledger on this device until you sign in again.',
        style: AppType.sans(11, height: 1.5, color: AppColors.textTertiary),
      ),
    ];
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      child: Row(children: [
        Expanded(
          child: Text(label,
              style: AppType.sans(13.5,
                  weight: FontWeight.w500, color: AppColors.textPrimary)),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(value,
              overflow: TextOverflow.ellipsis,
              style: AppType.sans(12.5,
                  weight: FontWeight.w500, color: AppColors.textTertiary)),
        ),
      ]),
    );
  }
}

/// Human copy for FirebaseAuthException codes surfaced by this screen.
String _describeAuthError(FirebaseAuthException e) {
  switch (e.code) {
    case 'invalid-email':
      return 'That email address doesn\'t look right.';
    case 'weak-password':
      return 'That password is too weak — use at least 6 characters.';
    case 'wrong-password':
    case 'invalid-credential':
      return 'Wrong password for that account.';
    case 'user-not-found':
      return 'No account exists for that email.';
    case 'user-disabled':
      return 'That account has been disabled.';
    case 'too-many-requests':
      return 'Too many attempts — try again in a little while.';
    case 'network-request-failed':
      return 'No connection — check your network and try again.';
    case 'web-context-canceled':
    case 'user-cancelled':
    case 'canceled':
      return 'Sign-in was cancelled.';
    case 'operation-not-allowed':
      return 'This sign-in method isn\'t enabled for the app yet.';
    default:
      return 'Sign-in failed (${e.code}). Please try again.';
  }
}
