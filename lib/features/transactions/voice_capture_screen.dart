import '../../core/money/money.dart';
import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/ledger_repository.dart';
import '../../data/providers.dart';
import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/models/tag.dart';
import '../../domain/shared/shared_models.dart';
import '../../domain/shared/split_math.dart';
import '../friends/add_shared_expense_screen.dart';
import 'add_transaction_screen.dart';

/// Speak a transaction. On-device speech-to-text transcribes the sentence, the
/// `parseVoiceTransaction` Cloud Function turns it into a draft, and we hand
/// that to the normal Add screen prefilled — the user always reviews and saves.
class VoiceCaptureScreen extends ConsumerStatefulWidget {
  const VoiceCaptureScreen({super.key});

  @override
  ConsumerState<VoiceCaptureScreen> createState() => _VoiceCaptureScreenState();
}

enum _Phase { idle, listening, thinking, error }

class _VoiceCaptureScreenState extends ConsumerState<VoiceCaptureScreen> {
  final SpeechToText _stt = SpeechToText();
  _Phase _phase = _Phase.idle;
  String _words = '';
  String? _error;

  /// iOS `pauseFor` is unreliable, so we drive our own end-of-speech timer:
  /// every recognized-words update rearms it, and 3s of silence ends capture.
  Timer? _silence;

  @override
  void initState() {
    super.initState();
    // Start listening the moment the screen opens — one tap on the mic, not two.
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _silence?.cancel();
    _stt.stop();
    super.dispose();
  }

  void _armSilenceTimer() {
    _silence?.cancel();
    _silence = Timer(const Duration(seconds: 3), () {
      if (_phase == _Phase.listening) _toggle(); // stop + parse
    });
  }

  Future<void> _toggle() async {
    // Tapping while listening stops early and parses; otherwise (re)start.
    if (_phase == _Phase.listening) {
      await _stt.stop();
      _parse();
    } else if (_phase != _Phase.thinking) {
      _start();
    }
  }

  Future<void> _start() async {
    final ok = await _stt.initialize(
      onStatus: (s) {
        // Auto-parse when the engine stops on its own after a silent pause.
        if (s == 'done' && _phase == _Phase.listening) _parse();
      },
      onError: (e) => setState(() {
        _phase = _Phase.error;
        _error = 'Mic error — check microphone permission.';
      }),
    );
    if (!ok) {
      setState(() {
        _phase = _Phase.error;
        _error = 'Speech recognition unavailable on this device.';
      });
      return;
    }
    setState(() {
      _phase = _Phase.listening;
      _words = '';
      _error = null;
    });
    _armSilenceTimer();
    await _stt.listen(
      onResult: (r) => setState(() {
        _words = r.recognizedWords;
        _armSilenceTimer(); // reset the 3s countdown on every new word
      }),
      listenOptions: SpeechListenOptions(
        listenFor: const Duration(seconds: 30),
        // Auto-stop ~2.5s after the user goes quiet.
        pauseFor: const Duration(seconds: 3),
        cancelOnError: true,
      ),
    );
  }

  Future<void> _parse() async {
    _silence?.cancel();
    final transcript = _words.trim();
    if (transcript.isEmpty) {
      setState(() => _phase = _Phase.idle);
      return;
    }
    setState(() => _phase = _Phase.thinking);
    try {
      final outcome = await runVoiceParse(ref, transcript);
      if (!mounted) return;
      switch (outcome) {
        // Exact/ratio or unresolved splits go to review; a confident equal
        // split auto-saves and lands on its detail screen.
        case VoiceSplit(:final connectionId, :final prefill):
          context.pushReplacement('/friends/$connectionId/add-expense',
              extra: prefill);
        case VoiceAutoSplit():
          final se = await createVoiceSplit(ref, outcome);
          if (!mounted) return;
          if (se == null) {
            context.pushReplacement(
                '/friends/${outcome.connection.id}/add-expense',
                extra: reviewPrefillFor(outcome));
          } else {
            context.pushReplacement('/txn/t_se_${se.id}');
          }
        case VoiceAutoCreate(:final txn):
          final writer = ref.read(transactionWriterProvider);
          if (writer == null) {
            context.pushReplacement('/add',
                extra: AddTransactionArgs(template: txn));
            return;
          }
          await writer.create(txn);
          if (!mounted) return;
          // Land on the saved transaction's detail screen (same one the
          // Activity tab opens) instead of a fleeting snackbar.
          context.pushReplacement('/txn/${txn.id}');
        case VoiceReview(:final txn, :final suggestedTagName):
          context.pushReplacement('/add',
              extra: AddTransactionArgs(
                  template: txn, suggestedTagName: suggestedTagName));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = "Couldn't read that — try again or add it manually.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 8, Insets.xl, 0),
            child: Row(children: [
              // Dimmed and inert while parsing/saving, so the screen can't be
              // dismissed out from under an in-flight write.
              GestureDetector(
                onTap: _phase == _Phase.thinking ? null : () => context.pop(),
                child: Text('Cancel',
                    style: AppType.sans(14,
                        weight: FontWeight.w500,
                        color: _phase == _Phase.thinking
                            ? AppColors.textQuaternary
                            : AppColors.textSecondary)),
              ),
              const Spacer(),
            ]),
          ),
          const Spacer(),
          Text(
            switch (_phase) {
              _Phase.listening => 'Listening…',
              _Phase.thinking => 'Reading that…',
              _Phase.error => 'Something went wrong',
              _Phase.idle => 'Tap and say the expense',
            },
            style: AppType.sans(15, weight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Text(
              _error ??
                  (_words.isEmpty
                      ? 'e.g. "Expense 120 for auto ride from HDFC savings"'
                      : _words),
              textAlign: TextAlign.center,
              style: AppType.sans(13.5,
                  color: _error != null
                      ? AppColors.terracottaText
                      : (_words.isEmpty
                          ? AppColors.textTertiary
                          : AppColors.textPrimary)),
            ),
          ),
          const Spacer(),
          GestureDetector(
            onTap: _phase == _Phase.thinking ? null : _toggle,
            child: Container(
              width: 92,
              height: 92,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _phase == _Phase.listening
                    ? AppColors.terracottaText
                    : AppColors.green,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                      color: AppColors.green.withValues(alpha: .25),
                      blurRadius: 16,
                      offset: const Offset(0, 4)),
                ],
              ),
              child: _phase == _Phase.thinking
                  ? const SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.5, color: Color(0xFFEAF3EC)))
                  : Icon(
                      _phase == _Phase.listening ? Icons.stop : Icons.mic,
                      size: 38,
                      color: const Color(0xFFEAF3EC)),
            ),
          ),
          const SizedBox(height: 60),
        ]),
      ),
    );
  }
}

/// The account list handed to the LLM — one entry per (asset or card)
/// sub-account, in the same `label` shape the Add-screen picker shows.
List<Map<String, String>> voiceAccountsPayload(LedgerRepository repo) => [
      for (final a in repo.accounts)
        for (final s in repo.subsOf(a.id))
          {
            'subAccountId': s.id,
            'accountId': a.id,
            'label': '${a.name} · ${s.name}',
            'type': a.type.label,
          },
    ];

/// Whether the parse targets a real friend split: only when the model flagged
/// isSplit AND returned a connectionId that exists in the user's live
/// connections. Otherwise null → fall back to a normal personal transaction.
/// Pure — unit-tested.
String? resolveSplitTarget(
    Map<String, dynamic> json, Set<String> liveConnectionIds) {
  if (json['isSplit'] != true) return null;
  final id = json['connectionId'] as String?;
  return (id != null && liveConnectionIds.contains(id)) ? id : null;
}

/// Whether a parsed transaction is safe to save without review: confident
/// enough and complete — a positive amount plus the account that holds the
/// money (source for expense, destination for income/refund). Transfers and
/// anything ambiguous fall through to the review form. Pure — unit-tested.
bool isAutoCreatable(LedgerTransaction txn, double confidence) {
  if (confidence < 0.8) return false;
  if (txn.amountMinor <= 0) return false;
  switch (txn.kind) {
    case TransactionKind.expense:
      // No category means the model either guessed nothing or named a tag we
      // don't have. Confidence about the *amount* says nothing about that, and
      // an uncategorized row silently distorts spend analytics — so send it to
      // review, where picking a tag is one tap. Transfers carry no tag by
      // design and are exempt.
      return txn.source != null && txn.tagId != null;
    case TransactionKind.income:
    case TransactionKind.refund:
      return txn.destination != null && txn.tagId != null;
    case TransactionKind.transfer:
      // A transfer needs both ends resolved and distinct.
      return txn.source != null &&
          txn.destination != null &&
          txn.source!.subAccountId != txn.destination!.subAccountId;
    default:
      return false;
  }
}

/// Maps the `parseVoiceTransaction` result into a draft [LedgerTransaction]
/// used only to prefill the Add screen. Unknown/absent account or tag ids are
/// dropped (the form then forces the user to pick), so a low-confidence parse
/// can never silently save to the wrong place. Pure — unit-tested.
LedgerTransaction buildVoiceTransaction(
    Map<String, dynamic> json, LedgerRepository repo) {
  final kind = TransactionKind.values
      .where((k) => k.name == json['kind'])
      .firstOrNull ??
      TransactionKind.expense;
  final amountMinor = (json['amountMinor'] as num?)?.toInt().abs() ?? 0;

  // Only trust ids that actually exist in the user's current data.
  final ref = _voiceAccountRef(repo, json['subAccountId'] as String?);
  final toRef = _voiceAccountRef(repo, json['toSubAccountId'] as String?);
  // A parse that lands on the "Uncategorized" placeholder counts as untagged:
  // it must go to review (see [isAutoCreatable]) where the suggested category
  // is one tap away.
  final tag = repo.tagById(json['tagId'] as String?);
  final tagId = (tag == null || tag.isProtected) ? null : tag.id;

  final isDestinationKind =
      kind == TransactionKind.income || kind == TransactionKind.refund;
  final isTransfer = kind == TransactionKind.transfer;
  final title = (json['title'] as String?)?.trim();
  final note = (json['note'] as String?)?.trim();

  return LedgerTransaction(
    id: 't_${DateTime.now().microsecondsSinceEpoch}',
    kind: kind,
    title: (title == null || title.isEmpty) ? kind.label : title,
    amountMinor: amountMinor,
    currency: (json['currency'] as String?)?.trim().isNotEmpty == true
        ? json['currency'] as String
        : Money.ledgerCurrency,
    date: DateTime.now(),
    description: (note == null || note.isEmpty) ? null : note,
    // Transfer moves source -> destination; income/refund land in destination;
    // everything else leaves from source.
    source: isDestinationKind ? null : ref,
    destination: isTransfer ? toRef : (isDestinationKind ? ref : null),
    tagId: isTransfer ? null : tagId,
    creationSource: CreationSource.manual,
  );
}

/// Resolves a model-returned subAccountId to an [AccountRef], or null when the
/// id is absent or doesn't exist in the user's live accounts (never trust an id
/// we didn't supply).
AccountRef? _voiceAccountRef(LedgerRepository repo, String? subId) {
  final sub = repo.subById(subId);
  return sub == null
      ? null
      : AccountRef(
          accountId: sub.accountId,
          subAccountId: sub.id,
          label: '${repo.accountById(sub.accountId)?.name ?? ''} · ${sub.name}',
        );
}

/// What a parsed voice transcript resolved to. The caller navigates — the
/// full-screen capture replaces its route, the push-to-talk overlay pushes —
/// so the classification lives here once and both surfaces share it.
sealed class VoiceOutcome {
  const VoiceOutcome();
}

class VoiceSplit extends VoiceOutcome {
  const VoiceSplit(this.connectionId, this.prefill);
  final String connectionId;
  final SharedExpensePrefill prefill;
}

/// A confident, equal, account-resolved split that is safe to create without
/// review. Carries exactly what `SharedWriter.createSharedExpense` needs; the
/// caller writes it and opens the resulting expense's detail screen.
class VoiceAutoSplit extends VoiceOutcome {
  const VoiceAutoSplit({
    required this.connection,
    required this.title,
    required this.totalMinor,
    required this.tagId,
    required this.payerAccount,
    required this.shares,
  });
  final Connection connection;
  final String title;
  final int totalMinor;
  final String? tagId;
  final AccountRef payerAccount;
  final List<ParticipantShare> shares;
}

class VoiceAutoCreate extends VoiceOutcome {
  const VoiceAutoCreate(this.txn);
  final LedgerTransaction txn;
}

class VoiceReview extends VoiceOutcome {
  const VoiceReview(this.txn, {this.suggestedTagName});
  final LedgerTransaction txn;

  /// A category the model proposed because none of the user's tags fit. The
  /// review screen offers it as a one-tap create; nothing is written until the
  /// user saves.
  final String? suggestedTagName;
}

/// The new-category name the parse proposed, or null when it resolved a real
/// tag, proposed nothing usable, or named a tag the user already has (matched
/// case-insensitively, so a suggestion never duplicates an existing category).
/// Pure — unit-tested.
String? voiceSuggestedTagName(
    Map<String, dynamic> json, LedgerRepository repo) {
  // "Uncategorized" is a placeholder, not a category: a parse that lands there
  // is exactly the case a suggestion is for.
  final resolved = repo.tagById(json['tagId'] as String?);
  if (resolved != null && !resolved.isProtected) return null;
  final name = (json['suggestedTagName'] as String?)?.trim();
  if (name == null || name.isEmpty) return null;
  final lower = name.toLowerCase();
  if (repo.tags.any((t) => t.name.trim().toLowerCase() == lower)) return null;
  return name;
}

/// Sends [transcript] to `parseVoiceTransaction` and classifies the result:
/// a real friend split, an auto-creatable transaction, or a review draft.
/// Throws on network/parse failure — the caller shows the error.
Future<VoiceOutcome> runVoiceParse(WidgetRef ref, String transcript) async {
  final repo = ref.read(ledgerRepositoryProvider);
  final (connPayload, liveConnIds) = await _voiceConnections(ref);
  final callable = FirebaseFunctions.instanceFor(region: 'asia-south1')
      .httpsCallable('parseVoiceTransaction');
  final res = await callable.call<Map<String, dynamic>>({
    'transcript': transcript,
    'accounts': voiceAccountsPayload(repo),
    // The seeded "Uncategorized" tag is deliberately withheld: it is a
    // placeholder, not a category, and offering it lets the model file
    // anything it can't place under it instead of proposing a real one.
    'tags': [
      for (final t in repo.tags)
        if (!t.isProtected) {'id': t.id, 'name': t.name},
    ],
    'connections': connPayload,
  });
  final json = Map<String, dynamic>.from(res.data);
  final txn = buildVoiceTransaction(json, repo);
  final splitId = resolveSplitTarget(json, liveConnIds);
  if (splitId != null) {
    final method = SplitMethod.values
        .where((m) => m.name == json['splitMethod'])
        .firstOrNull;
    final payFrom = txn.source ?? txn.destination;
    final confidence = (json['confidence'] as num?)?.toDouble() ?? 0;
    final total = (json['amountMinor'] as num?)?.toInt().abs() ?? 0;
    final title = (json['title'] as String?)?.trim();

    // Auto-create only a confident, EQUAL, account-resolved split — exact/ratio
    // or anything unresolved still goes to review, since a wrong number on a
    // friend's ledger is worse than one extra tap.
    // Same rule as a plain entry: an uncategorized parse never auto-saves.
    if (method == SplitMethod.equal &&
        confidence >= 0.8 &&
        payFrom != null &&
        txn.tagId != null &&
        total > 0) {
      final me = ref.read(sharedUserProvider);
      final conn = me == null
          ? null
          : (await ref.read(sharedLedgerProvider.future))
              .connections
              .where((c) => c.id == splitId)
              .firstOrNull;
      if (me != null && conn != null) {
        final friendUid = conn.otherUid(me.uid);
        final result = computeShares(
          totalMinor: total,
          method: SplitMethod.equal,
          participants: [SplitParticipant(me.uid), SplitParticipant(friendUid)],
          payerId: me.uid,
        );
        return VoiceAutoSplit(
          connection: conn,
          title: (title == null || title.isEmpty) ? 'Shared expense' : title,
          totalMinor: total,
          tagId: txn.tagId,
          payerAccount: payFrom,
          shares: [
            for (final e in result.shares.entries)
              ParticipantShare(uid: e.key, amountMinor: e.value),
          ],
        );
      }
    }

    // splitRatio is [payerParts, friendParts] when the model parsed a ratio.
    final ratio = json['splitRatio'];
    final hasRatio = ratio is List && ratio.length == 2;
    return VoiceSplit(
      splitId,
      SharedExpensePrefill(
        title: (json['title'] as String?)?.trim(),
        amountMinor: (json['amountMinor'] as num?)?.toInt().abs(),
        method: SplitMethod.values
            .where((m) => m.name == json['splitMethod'])
            .firstOrNull,
        // Reuse the same account/tag resolution as a non-split draft so a
        // split doesn't silently drop what the model already matched. A split
        // is an expense, but guard the kind: if the model mis-kinded it the
        // account lands in destination, so fall back to it.
        payFrom: txn.source ?? txn.destination,
        tagId: txn.tagId,
        suggestedTagName: voiceSuggestedTagName(json, repo),
        payerShareMinor: (json['payerShareMinor'] as num?)?.toInt().abs(),
        friendShareMinor: (json['friendShareMinor'] as num?)?.toInt().abs(),
        payerWeight: hasRatio ? (ratio[0] as num?)?.toInt() : null,
        friendWeight: hasRatio ? (ratio[1] as num?)?.toInt() : null,
      ),
    );
  }
  final confidence = (json['confidence'] as num?)?.toDouble() ?? 0;
  // A suggested category means tagId is null, so `isAutoCreatable` already
  // routes this to review — creating a tag is the user's call, never ours.
  return isAutoCreatable(txn, confidence)
      ? VoiceAutoCreate(txn)
      : VoiceReview(txn, suggestedTagName: voiceSuggestedTagName(json, repo));
}

/// Writes an auto-split shared expense and returns it, or null when no shared
/// writer is available (not signed in) — the caller then falls back to review.
Future<SharedExpense?> createVoiceSplit(
    WidgetRef ref, VoiceAutoSplit s) async {
  final writer = ref.read(sharedWriterProvider);
  if (writer == null) return null;
  return writer.createSharedExpense(
    connection: s.connection,
    title: s.title,
    currency: Money.ledgerCurrency,
    totalMinor: s.totalMinor,
    date: DateTime.now(),
    method: SplitMethod.equal,
    shares: s.shares,
    payerAccount: s.payerAccount,
    tagId: s.tagId,
  );
}

/// Review prefill used when an auto-split can't be written directly.
SharedExpensePrefill reviewPrefillFor(VoiceAutoSplit s) => SharedExpensePrefill(
      title: s.title,
      amountMinor: s.totalMinor,
      method: SplitMethod.equal,
      payFrom: s.payerAccount,
      tagId: s.tagId,
    );

/// (payload, live-ids) of the user's friend connections for the LLM to match
/// a spoken friend name against. Empty when not signed in with a connection.
Future<(List<Map<String, String>>, Set<String>)> _voiceConnections(
    WidgetRef ref) async {
  final me = ref.read(sharedUserProvider);
  if (me == null) return (<Map<String, String>>[], <String>{});
  try {
    final ledger = await ref.read(sharedLedgerProvider.future);
    final payload = <Map<String, String>>[];
    final ids = <String>{};
    for (final c in ledger.connections) {
      final friendUid = c.otherUid(me.uid);
      payload.add({'id': c.id, 'name': c.displayName(friendUid)});
      ids.add(c.id);
    }
    return (payload, ids);
  } catch (_) {
    return (<Map<String, String>>[], <String>{});
  }
}
