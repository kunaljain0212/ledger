import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../core/money/money.dart';
import '../core/money/money_formatter.dart';

/// Ledger currencies the app can record in (ISO-4217, all with 2 decimals —
/// amount entry assumes cents/paise). A ledger holds exactly one; there is no
/// FX, so the choice is only changeable while the ledger has no money records.
const List<(String code, String name)> kCurrencyOptions = [
  ('INR', 'Indian rupee'),
  ('USD', 'US dollar'),
  ('EUR', 'Euro'),
  ('GBP', 'British pound'),
  ('AED', 'UAE dirham'),
  ('SGD', 'Singapore dollar'),
  ('CAD', 'Canadian dollar'),
  ('AUD', 'Australian dollar'),
];

/// Normalises a stored currency value to a supported ISO code. Older builds
/// stored the display string ('₹ INR'), so the last token is taken.
String normalizeCurrency(String? raw) {
  final code = (raw ?? '').trim().split(' ').last.toUpperCase();
  return kCurrencyOptions.any((c) => c.$1 == code) ? code : 'INR';
}

/// Display label for a currency code, e.g. `₹ INR`.
String currencyLabel(String code) {
  final symbol = MoneyFormatter.symbol(code).trim();
  return symbol == code ? code : '$symbol $code';
}

/// Best guess at a new user's currency from the device region; INR (the launch
/// market) when the region is unknown or unsupported.
String currencyForRegion(String? countryCode) => switch (countryCode?.toUpperCase()) {
      'US' => 'USD',
      'GB' => 'GBP',
      'AE' => 'AED',
      'SG' => 'SGD',
      'CA' => 'CAD',
      'AU' => 'AUD',
      'DE' || 'FR' || 'ES' || 'IT' || 'NL' || 'IE' || 'BE' || 'AT' || 'PT' ||
      'FI' || 'GR' => 'EUR',
      _ => 'INR',
    };

/// The selectable date-format options (stored verbatim as example strings so
/// the settings UI round-trips them directly).
const List<String> kDateFormatOptions = [
  '26 Jul 2026',
  'Jul 26, 2026',
  '2026-07-26',
  '26/07/2026',
];

/// Formats [date] according to the persisted date-format setting [option]
/// (one of [kDateFormatOptions]). Exported for gradual adoption across
/// screens; the More screen preview uses it today.
String formatLedgerDate(DateTime date, String option) {
  final pattern = switch (option) {
    'Jul 26, 2026' => 'MMM d, y',
    '2026-07-26' => 'y-MM-dd',
    '26/07/2026' => 'dd/MM/y',
    _ => 'd MMM y', // default: '26 Jul 2026'
  };
  return DateFormat(pattern).format(date);
}

/// The selectable "Lock after" options.
const List<String> kLockAfterOptions = [
  'Immediately',
  'After 1 minute',
  'After 5 minutes',
  'After 15 minutes',
];

/// How long the app may stay in the background before it re-locks, for the
/// persisted "Lock after" setting [option]. Unknown values lock immediately.
Duration lockAfterDuration(String option) => switch (option) {
      'After 1 minute' => const Duration(minutes: 1),
      'After 5 minutes' => const Duration(minutes: 5),
      'After 15 minutes' => const Duration(minutes: 15),
      _ => Duration.zero,
    };

/// User-facing app preferences, persisted to `users/{uid}.settings` (the same
/// document that holds `hiddenBalances`). Values are stored as their display
/// strings so the settings UI round-trips them directly; nothing here parses
/// them yet beyond display, but each choice survives restarts and syncs.
class AppSettings {
  const AppSettings({
    this.currency = 'INR',
    this.dateFormat = '26 Jul 2026',
    this.startOfWeek = 'Monday',
    this.financialMonthStart = '1st',
    this.appearance = 'System',
    this.lockAfter = 'Immediately',
  });

  /// ISO-4217 ledger currency (see [kCurrencyOptions]).
  final String currency;
  final String dateFormat;
  final String startOfWeek;
  final String financialMonthStart;
  final String appearance;
  final String lockAfter;

  AppSettings copyWith({
    String? currency,
    String? dateFormat,
    String? startOfWeek,
    String? financialMonthStart,
    String? appearance,
    String? lockAfter,
  }) =>
      AppSettings(
        currency: currency ?? this.currency,
        dateFormat: dateFormat ?? this.dateFormat,
        startOfWeek: startOfWeek ?? this.startOfWeek,
        financialMonthStart: financialMonthStart ?? this.financialMonthStart,
        appearance: appearance ?? this.appearance,
        lockAfter: lockAfter ?? this.lockAfter,
      );

  Map<String, dynamic> toMap() => {
        'currency': currency,
        'dateFormat': dateFormat,
        'startOfWeek': startOfWeek,
        'financialMonthStart': financialMonthStart,
        'appearance': appearance,
        'lockAfter': lockAfter,
      };

  /// Reads app settings out of the nested `settings` map on the user doc,
  /// falling back to defaults for any missing key.
  factory AppSettings.fromSettings(Map<String, dynamic>? s) {
    const d = AppSettings();
    if (s == null) return d;
    return AppSettings(
      currency: normalizeCurrency(s['currency'] as String?),
      dateFormat: s['dateFormat'] as String? ?? d.dateFormat,
      startOfWeek: s['startOfWeek'] as String? ?? d.startOfWeek,
      financialMonthStart: s['financialMonthStart'] as String? ?? d.financialMonthStart,
      appearance: s['appearance'] as String? ?? d.appearance,
      lockAfter: s['lockAfter'] as String? ?? d.lockAfter,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.currency == currency &&
      other.dateFormat == dateFormat &&
      other.startOfWeek == startOfWeek &&
      other.financialMonthStart == financialMonthStart &&
      other.appearance == appearance &&
      other.lockAfter == lockAfter;

  @override
  int get hashCode => Object.hash(
      currency, dateFormat, startOfWeek, financialMonthStart, appearance, lockAfter);
}

/// Current app settings. Defaults locally; when signed in, the Firebase layer
/// injects [AppSettingsNotifier.persist] and streams the saved values in (see
/// `data/firestore/firebase_providers.dart`).
final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettings>(AppSettingsNotifier.new);

class AppSettingsNotifier extends Notifier<AppSettings> {
  /// Injected by the Firebase layer to persist changes; no-op in fixture mode.
  Future<void> Function(AppSettings)? persist;

  @override
  AppSettings build() {
    Money.ledgerCurrency = const AppSettings().currency;
    return const AppSettings();
  }

  @override
  set state(AppSettings value) {
    // Money's default currency follows the ledger setting.
    Money.ledgerCurrency = value.currency;
    super.state = value;
  }

  /// Applies a change locally and persists it (fire-and-forget).
  void update(AppSettings settings) {
    state = settings;
    persist?.call(settings);
  }

  /// Sets from a remote snapshot without re-persisting.
  void setLocal(AppSettings settings) => state = settings;
}
