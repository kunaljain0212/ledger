import 'package:flutter/foundation.dart';

/// A precision-safe monetary amount.
///
/// Money is stored as an integer number of **minor units** (e.g. paise for
/// INR) together with its [currency]. Binary floating point is never used for
/// persisted money — see the invariant documented in
/// `docs/adr/0002-ledger-source-of-truth.md`.
///
/// Amounts are signed: positive = inflow to the entity holding it, negative =
/// outflow / debt. Callers decide sign semantics; [MoneyText] renders the sign
/// with an explicit glyph so colour is never the only cue.
@immutable
class Money implements Comparable<Money> {
  /// [currency] defaults to the ledger currency ([ledgerCurrency]).
  Money(this.minorUnits, {String? currency})
      : currency = currency ?? ledgerCurrency;

  /// The signed-in user's ledger currency (ISO-4217), chosen at onboarding and
  /// stored in `users/{uid}.settings.currency`. A ledger holds one currency:
  /// the setting can only change while the ledger has no money records (see
  /// `AppSettings`), so every record and aggregate shares it. Kept in sync by
  /// `AppSettingsNotifier`; INR until the user's settings load.
  static String ledgerCurrency = 'INR';

  /// Amount in minor units (paise for INR). May be negative.
  final int minorUnits;

  /// ISO-4217 currency code. Totals across differing currencies must never be
  /// summed — see [MoneyBucket].
  final String currency;

  /// Zero in the ledger currency.
  static Money get zero => Money(0);

  /// Builds from a major-unit value (rupees) — for fixtures and parsing only.
  factory Money.fromMajor(num major, {String? currency}) {
    final c = currency ?? ledgerCurrency;
    return Money((major * _minorPerMajor(c)).round(), currency: c);
  }

  /// Fractional digits for the currency (2 for INR/USD).
  int get decimals => _decimals(currency);

  bool get isZero => minorUnits == 0;
  bool get isNegative => minorUnits < 0;
  bool get isPositive => minorUnits > 0;

  Money get abs => Money(minorUnits.abs(), currency: currency);
  Money operator -() => Money(-minorUnits, currency: currency);

  Money operator +(Money other) {
    _assertSameCurrency(other);
    return Money(minorUnits + other.minorUnits, currency: currency);
  }

  Money operator -(Money other) {
    _assertSameCurrency(other);
    return Money(minorUnits - other.minorUnits, currency: currency);
  }

  double get major => minorUnits / _minorPerMajor(currency);

  void _assertSameCurrency(Money other) {
    assert(
      other.currency == currency,
      'Cannot combine $currency with ${other.currency}. '
      'Keep currencies separate (no FX in v1).',
    );
  }

  @override
  int compareTo(Money other) {
    _assertSameCurrency(other);
    return minorUnits.compareTo(other.minorUnits);
  }

  @override
  bool operator ==(Object other) =>
      other is Money &&
      other.minorUnits == minorUnits &&
      other.currency == currency;

  @override
  int get hashCode => Object.hash(minorUnits, currency);

  @override
  String toString() => 'Money($minorUnits $currency)';

  static int _minorPerMajor(String currency) {
    switch (_decimals(currency)) {
      case 0:
        return 1;
      case 3:
        return 1000;
      default:
        return 100;
    }
  }

  static int _decimals(String currency) {
    switch (currency) {
      case 'JPY':
      case 'KRW':
        return 0;
      default:
        return 2;
    }
  }
}

/// Sums money per-currency without ever combining currencies (no FX in v1).
/// Used for net-worth style totals that may span accounts in different
/// currencies — the UI renders each bucket separately.
class MoneyBucket {
  final Map<String, int> _byCurrency = {};

  void add(Money m) => _byCurrency.update(
        m.currency,
        (v) => v + m.minorUnits,
        ifAbsent: () => m.minorUnits,
      );

  Iterable<Money> get totals =>
      _byCurrency.entries.map((e) => Money(e.value, currency: e.key));

  /// The single total when everything is one currency, else null.
  Money? get single =>
      _byCurrency.length == 1 ? totals.first : (_byCurrency.isEmpty ? Money.zero : null);

  bool get isMultiCurrency => _byCurrency.length > 1;
}
