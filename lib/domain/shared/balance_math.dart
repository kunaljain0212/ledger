/// Pure balance derivation for shared expenses (PRD §8.7).
///
/// The obligation/settlement records are the source of truth; balances are
/// derived here, per (friend, currency), with no persisted cache and no
/// cross-currency netting (BALANCE-001). Sign convention throughout:
/// **positive = the friend owes me**, negative = I owe the friend.
library;

import 'shared_models.dart';

/// One (friend, currency) balance. [netMinor] is settleable (confirmed only);
/// [disputedMinor] is the magnitude currently excluded by disputes;
/// [pendingMinor] is signed settlement amounts awaiting confirmation.
class FriendBalance {
  const FriendBalance({
    required this.currency,
    required this.netMinor,
    this.disputedMinor = 0,
    this.pendingMinor = 0,
  });

  final String currency;
  final int netMinor;
  final int disputedMinor;
  final int pendingMinor;

  bool get friendOwesMe => netMinor > 0;
  bool get iOweFriend => netMinor < 0;
  bool get isSettled => netMinor == 0;
}

/// Derives every currency balance between [myUid] and [friendUid] from the
/// given expenses and settlements (already scoped to this pair). Cancelled
/// expenses and non-confirmed/rejected settlements never affect the net;
/// disputed shares are excluded from the net but summed into `disputedMinor`.
List<FriendBalance> friendBalances({
  required String myUid,
  required String friendUid,
  required List<SharedExpense> expenses,
  required List<Settlement> settlements,
}) {
  final net = <String, int>{};
  final disputed = <String, int>{};
  final pending = <String, int>{};

  for (final e in expenses) {
    if (!e.isActive) continue;
    if (!(e.memberUids.contains(myUid) && e.memberUids.contains(friendUid))) {
      continue;
    }
    // Only the pairwise obligation between me and the friend matters here.
    final sign = e.creatorId == myUid
        ? 1 // friend's share is owed to me
        : (e.creatorId == friendUid ? -1 : 0); // my share is owed to the friend
    if (sign == 0) continue;
    final debtorUid = e.creatorId == myUid ? friendUid : myUid;
    final share = e.shareFor(debtorUid);
    if (share == null) continue;
    if (share.state == ShareState.disputed) {
      disputed.update(e.currency, (v) => v + share.amountMinor,
          ifAbsent: () => share.amountMinor);
    } else {
      net.update(e.currency, (v) => v + sign * share.amountMinor,
          ifAbsent: () => sign * share.amountMinor);
    }
  }

  for (final s in settlements) {
    if (!(s.memberUids.contains(myUid) && s.memberUids.contains(friendUid))) {
      continue;
    }
    // A payment from the friend reduces what the friend owes me (−); a payment
    // from me reduces what I owe the friend, i.e. raises the net toward me (+).
    final signed = s.fromUid == friendUid ? -s.amountMinor : s.amountMinor;
    if (s.isConfirmed) {
      net.update(s.currency, (v) => v + signed, ifAbsent: () => signed);
    } else if (s.isPending) {
      pending.update(s.currency, (v) => v + signed, ifAbsent: () => signed);
    }
  }

  final currencies = {...net.keys, ...disputed.keys, ...pending.keys};
  final out = [
    for (final c in currencies)
      FriendBalance(
        currency: c,
        netMinor: net[c] ?? 0,
        disputedMinor: disputed[c] ?? 0,
        pendingMinor: pending[c] ?? 0,
      ),
  ];
  // Deterministic order: largest magnitude first, then currency code.
  out.sort((a, b) {
    final m = b.netMinor.abs().compareTo(a.netMinor.abs());
    return m != 0 ? m : a.currency.compareTo(b.currency);
  });
  return out;
}

/// One line of a settlement's "what this clears" preview.
class Allocation {
  const Allocation(this.expenseId, this.amountMinor, this.type);
  final String expenseId;
  final int amountMinor;
  final AllocationType type;
}

enum AllocationType { payment, offset }

/// Deterministic allocation preview for a settlement of [amountMinor] paid by
/// [payerUid] to the friend, oldest-first (FIFO by expense date then created-at)
/// over the confirmed obligations the payer owes (SETTLE-003). Mutual offsets
/// in the opposite direction are cancelled first. Display-only; the persisted
/// net already reflects the settlement.
///
/// [expenses] must be the confirmed shared expenses for this pair, one currency.
List<Allocation> previewAllocation({
  required String payerUid,
  required String friendUid,
  required int amountMinor,
  required List<SharedExpense> expenses,
}) {
  int order(SharedExpense e) =>
      e.date.millisecondsSinceEpoch; // FIFO by expense date
  final active = expenses.where((e) => e.isActive).toList()
    ..sort((a, b) {
      final d = order(a).compareTo(order(b));
      return d != 0
          ? d
          : (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0));
    });

  // Obligations the payer owes the friend (friend is creditor/creator).
  final iOwe = <(String, int)>[];
  // Obligations the friend owes the payer (offset candidates).
  final owesMe = <(String, int)>[];
  for (final e in active) {
    if (e.creatorId == friendUid) {
      final s = e.shareFor(payerUid);
      if (s != null && s.isConfirmed && s.amountMinor > 0) {
        iOwe.add((e.id, s.amountMinor));
      }
    } else if (e.creatorId == payerUid) {
      final s = e.shareFor(friendUid);
      if (s != null && s.isConfirmed && s.amountMinor > 0) {
        owesMe.add((e.id, s.amountMinor));
      }
    }
  }

  final out = <Allocation>[];

  // Mutual offset first: cancel my oldest debts against the friend's oldest
  // debts, oldest-first on both sides.
  var oi = 0, om = 0;
  var offA = iOwe.isEmpty ? 0 : iOwe[0].$2;
  var offB = owesMe.isEmpty ? 0 : owesMe[0].$2;
  while (oi < iOwe.length && om < owesMe.length) {
    final take = offA < offB ? offA : offB;
    out.add(Allocation(iOwe[oi].$1, take, AllocationType.offset));
    offA -= take;
    offB -= take;
    if (offA == 0 && ++oi < iOwe.length) offA = iOwe[oi].$2;
    if (offB == 0 && ++om < owesMe.length) offB = owesMe[om].$2;
  }

  // Payment allocation second: FIFO over the remaining owed amounts.
  var remaining = amountMinor;
  // Continue from where offsets left off on my-debt side.
  if (oi < iOwe.length && offA > 0) {
    final take = remaining < offA ? remaining : offA;
    if (take > 0) {
      out.add(Allocation(iOwe[oi].$1, take, AllocationType.payment));
      remaining -= take;
    }
    oi++;
  }
  for (; oi < iOwe.length && remaining > 0; oi++) {
    final owed = iOwe[oi].$2;
    final take = remaining < owed ? remaining : owed;
    out.add(Allocation(iOwe[oi].$1, take, AllocationType.payment));
    remaining -= take;
  }
  return out;
}
