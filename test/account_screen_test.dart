import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ledger/core/theme/app_theme.dart';
import 'package:ledger/data/firestore/firebase_providers.dart';
import 'package:ledger/features/auth/account_screen.dart';

/// Minimal fakes for the read-only [User] surface the Account screen renders.
/// The screen only calls network methods from button handlers, so rendering
/// tests never need a real FirebaseAuth instance.
class _FakeUserInfo extends Fake implements UserInfo {
  _FakeUserInfo(this.providerId, this.email);
  @override
  final String providerId;
  @override
  final String? email;
}

class _FakeUser extends Fake implements User {
  _FakeUser({
    required this.isAnonymous,
    this.email,
    this.providerData = const [],
  });
  @override
  final bool isAnonymous;
  @override
  final String? email;
  @override
  final List<UserInfo> providerData;
}

Widget _host(User? user) => ProviderScope(
      overrides: [
        currentUserProvider.overrideWith((ref) => Stream.value(user)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: const AccountScreen(),
      ),
    );

void main() {
  const size = Size(430, 1400);

  void sizeUp(WidgetTester tester) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  testWidgets('anonymous state explains the risk and offers both link paths',
      (tester) async {
    sizeUp(tester);
    await tester
        .pumpWidget(_host(_FakeUser(isAnonymous: true)));
    await tester.pumpAndSettle();

    expect(find.text('Back up your ledger'), findsOneWidget);
    // ADR-0001: the device-bound risk must be stated at the point of linking.
    expect(find.textContaining('anonymous identity'), findsOneWidget);
    expect(find.textContaining('cannot be recovered'), findsOneWidget);
    // Both link paths are offered.
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Back up with email'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    // No linked-state UI.
    expect(find.text('Sign out'), findsNothing);
  });

  testWidgets('null auth state (e.g. no Firebase) renders the anonymous state',
      (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(null));
    await tester.pumpAndSettle();

    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Sign out'), findsNothing);
  });

  testWidgets('linked state shows provider, email and sign-out', (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(_FakeUser(
      isAnonymous: false,
      email: 'rajat@example.com',
      providerData: [_FakeUserInfo('google.com', 'rajat@example.com')],
    )));
    await tester.pumpAndSettle();

    expect(find.text('Backed up'), findsOneWidget);
    expect(find.text('Google'), findsOneWidget);
    expect(find.text('rajat@example.com'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    // Link CTAs are gone.
    expect(find.text('Continue with Google'), findsNothing);
    expect(find.text('Back up with email'), findsNothing);
  });

  testWidgets('sign-out asks for confirmation with the fresh-ledger warning',
      (tester) async {
    sizeUp(tester);
    await tester.pumpWidget(_host(_FakeUser(
      isAnonymous: false,
      email: 'rajat@example.com',
      providerData: [_FakeUserInfo('password', 'rajat@example.com')],
    )));
    await tester.pumpAndSettle();

    expect(find.text('Email & password'), findsOneWidget);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out?'), findsOneWidget);
    expect(find.textContaining('will start over with a fresh, empty ledger'),
        findsOneWidget);

    // Cancelling leaves the linked state untouched (no auth call is made).
    await tester.tap(find.text('Stay signed in'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out?'), findsNothing);
    expect(find.text('Backed up'), findsOneWidget);
  });
}
