/// Pure, deterministic split math for shared expenses (PRD §8.4).
///
/// All amounts are minor units (paise). No floating point touches persisted
/// money. The rounding rule (ROUND-RULE / SPLIT-002) is: compute each share by
/// floor division, then assign the entire remainder to the **payer's** share —
/// or, if the payer has no share, to the first participant. The bias is against
/// the creator, so it is abuse-safe and trivially explainable in the UI.
library;

enum SplitMethod {
  equal,
  exact,
  ratio;

  String get label => switch (this) {
        SplitMethod.equal => 'Equal',
        SplitMethod.exact => 'Exact',
        SplitMethod.ratio => 'Ratio',
      };
}

/// One row in the split builder. [weight] is used only for ratio splits (1–999);
/// [exactMinor] only for exact splits. Participants are ordered; the order is
/// what "first participant" means for remainder assignment.
class SplitParticipant {
  const SplitParticipant(this.uid, {this.weight = 1, this.exactMinor = 0});
  final String uid;
  final int weight;
  final int exactMinor;

  Map<String, dynamic> toMap() =>
      {'uid': uid, 'weight': weight, 'exactMinor': exactMinor};

  factory SplitParticipant.fromMap(Map<String, dynamic> m) => SplitParticipant(
        m['uid'] as String,
        weight: (m['weight'] as num?)?.toInt() ?? 1,
        exactMinor: (m['exactMinor'] as num?)?.toInt() ?? 0,
      );
}

/// The computed shares plus which participant absorbed the rounding remainder
/// (null when there was no remainder). The UI surfaces [remainderUid] as
/// "Rounding: +₹0.01 added to your share".
class SplitResult {
  const SplitResult(this.shares, {this.remainderUid, this.remainderMinor = 0});

  /// uid → share in minor units. Preserves participant order via insertion.
  final Map<String, int> shares;
  final String? remainderUid;
  final int remainderMinor;

  int get totalMinor => shares.values.fold(0, (a, b) => a + b);
}

/// Computes each participant's share. [participants] must contain exactly the
/// people with a share (a payer excluded via "I'm not part of this" simply is
/// not in the list). [payerId] may or may not appear in [participants].
///
/// - equal: floor-divide the total; remainder to payer (else first).
/// - ratio: weighted floor division; remainder to payer (else first).
/// - exact: uses each row's [exactMinor] verbatim (validate with [remainingFor]).
SplitResult computeShares({
  required int totalMinor,
  required SplitMethod method,
  required List<SplitParticipant> participants,
  required String payerId,
}) {
  if (participants.isEmpty) return const SplitResult({});
  final shares = <String, int>{for (final p in participants) p.uid: 0};

  if (method == SplitMethod.exact) {
    for (final p in participants) {
      shares[p.uid] = p.exactMinor;
    }
    return SplitResult(shares);
  }

  final weights = <String, int>{
    for (final p in participants)
      p.uid: method == SplitMethod.ratio ? p.weight : 1,
  };
  final sumW = weights.values.fold(0, (a, b) => a + b);
  if (sumW <= 0) return SplitResult(shares);

  var assigned = 0;
  for (final p in participants) {
    final share = (totalMinor * weights[p.uid]!) ~/ sumW;
    shares[p.uid] = share;
    assigned += share;
  }

  final remainder = totalMinor - assigned;
  String? remUid;
  if (remainder != 0) {
    remUid = shares.containsKey(payerId) ? payerId : participants.first.uid;
    shares[remUid] = shares[remUid]! + remainder;
  }
  return SplitResult(shares, remainderUid: remUid, remainderMinor: remainder);
}

/// For the live exact-split validator footer: `total − Σ entered`. Positive =
/// still to assign; negative = over; zero = save-enabled.
int remainingFor(int totalMinor, List<SplitParticipant> participants) =>
    totalMinor - participants.fold(0, (a, p) => a + p.exactMinor);

/// SPLIT-004: every non-payer participant must have a strictly positive share.
/// Returns the offending uids (empty = valid).
List<String> zeroNonPayerShares(SplitResult result, String payerId) => [
      for (final e in result.shares.entries)
        if (e.key != payerId && e.value <= 0) e.key,
    ];
