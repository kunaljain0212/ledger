import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:ledger/features/auth/auth_service.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/firebase_providers.dart';
import 'package:ledger/features/onboarding/sign_in_screen.dart';
import 'package:ledger/features/auth/google_auth.dart';

class _CredentialResult extends Fake implements UserCredential {}

class _User extends Fake implements User {
  AuthCredential? linked;
  Object? linkError;

  @override
  Future<UserCredential> linkWithCredential(AuthCredential credential) async {
    linked = credential;
    if (linkError != null) throw linkError!;
    return _CredentialResult();
  }
}

class _Auth extends Fake implements FirebaseAuth {
  _Auth([this.currentUser]);
  @override
  final User? currentUser;
  AuthCredential? signedIn;
  bool usedProvider = false;

  @override
  Future<UserCredential> signInWithCredential(AuthCredential credential) async {
    signedIn = credential;
    return _CredentialResult();
  }

  @override
  Future<UserCredential> signInWithProvider(AuthProvider provider) async {
    usedProvider = true;
    return _CredentialResult();
  }
}

void main() {
  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  final credential = GoogleAuthProvider.credential(idToken: 'test-token');

  test(
    'Android Google login exchanges a native credential with Firebase',
    () async {
      final auth = _Auth();
      await AuthService(
        auth,
        googleCredential: () async => credential,
      ).signInWithGoogle();
      expect(auth.signedIn, same(credential));
      expect(auth.usedProvider, isFalse);
    },
  );

  test(
    'Google linking keeps the current user and does not sign into another',
    () async {
      final user = _User();
      final auth = _Auth(user);
      await AuthService(
        auth,
        googleCredential: () async => credential,
      ).linkWithGoogle();
      expect(user.linked, same(credential));
      expect(auth.signedIn, isNull);
    },
  );

  test(
    'link conflict reaches the caller without switching identities',
    () async {
      final conflict = FirebaseAuthException(code: 'credential-already-in-use');
      final user = _User()..linkError = conflict;
      final auth = _Auth(user);
      await expectLater(
        AuthService(
          auth,
          googleCredential: () async => credential,
        ).linkWithGoogle(),
        throwsA(same(conflict)),
      );
      expect(auth.signedIn, isNull);
    },
  );

  test(
    'link with no current user signs in using the native credential',
    () async {
      final auth = _Auth();
      await AuthService(
        auth,
        googleCredential: () async => credential,
      ).linkWithGoogle();
      expect(auth.signedIn, same(credential));
    },
  );

  test('iOS retains its configured Firebase provider flow', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final auth = _Auth();
    await AuthService(
      auth,
      googleCredential: () async => fail('Native Android flow'),
    ).signInWithGoogle();
    expect(auth.usedProvider, isTrue);
  });

  testWidgets('Google configuration failure stays visible and allows retry', (
    tester,
  ) async {
    var attempts = 0;
    final service = AuthService(
      _Auth(),
      googleCredential: () async {
        attempts++;
        throw FirebaseAuthException(code: 'google-client-configuration');
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authServiceProvider.overrideWithValue(service)],
        child: MaterialApp(theme: AppTheme.light(), home: const SignInScreen()),
      ),
    );
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('not configured for this app build'),
      findsOneWidget,
    );
    await tester.tap(find.text('Continue with Google'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(
      find.textContaining('not configured for this app build'),
      findsOneWidget,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  test('native Google failures have actionable, safe UI messages', () {
    for (final code in GoogleSignInExceptionCode.values) {
      final mapped = googleAuthErrorCode(code);
      final error = FirebaseAuthException(
        code: mapped,
        message: 'private SDK details',
      );
      expect(describeAuthError(error), isNot(contains('private SDK details')));
      expect(describeAuthError(error), isNot(contains('Sign-in failed (')));
      // Credential Manager also reports some configuration failures as canceled.
      // Keep that message visible so a persistent failure is diagnosable.
      expect(isAuthCancel(error), isFalse);
    }
    expect(
      describeAuthError(
        FirebaseAuthException(code: 'google-client-configuration'),
      ),
      contains('not configured for this app build'),
    );
    expect(
      describeAuthError(
        FirebaseAuthException(code: 'google-provider-unavailable'),
      ),
      contains('Update Google Play services'),
    );
  });
}
