import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/firebase/firebase_bootstrap.dart';

/// Product analytics (Firebase Analytics, same project as Auth/Firestore).
///
/// Activation funnel: `onboarding_started` → `signup_started` →
/// `signup_completed` → `onboarding_completed` → `dashboard_viewed` →
/// `first_transaction_started` → `first_transaction_completed` /
/// `first_transaction_failed`.
///
/// Params are limited to non-sensitive dimensions (variant, method, currency
/// code, kind, error code, elapsed seconds). Never pass amounts, notes, titles,
/// balances or emails.
final analyticsProvider = Provider<Analytics>((_) => Analytics(
    FirebaseBootstrap.isInitialized ? FirebaseAnalytics.instance : null));

class Analytics {
  Analytics(this._analytics);
  final FirebaseAnalytics? _analytics;

  /// Fire-and-forget; analytics must never break a user flow.
  void log(String name, [Map<String, Object>? params]) {
    final analytics = _analytics;
    if (analytics == null) return;
    analytics.logEvent(name: name, parameters: params).catchError((_) {});
  }
}
