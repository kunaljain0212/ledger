import 'package:cloud_firestore/cloud_firestore.dart';

import '../../domain/enums.dart';
import '../../domain/models/ledger_transaction.dart';
import '../../domain/recurrence.dart' as recur;
import '../../domain/models/recurring_rule.dart';
import '../../domain/models/tag.dart';
import 'firestore_refs.dart';

/// Persists recurring-rule state changes (pause/resume/skip/end/create).
class RecurringWriter {
  RecurringWriter(this.refs);
  final FirestoreRefs refs;

  Future<void> setState(String ruleId, RecurringState state) =>
      refs.recurringRules.doc(ruleId).set({
        'state': state.name,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  /// Skips the rule's next occurrence by marking it as generated (advancing
  /// `lastGeneratedAt` to the skipped date, exactly like [markGenerated]) and
  /// stepping `nextOccurrence` by the rule's actual interval. Advancing only
  /// `nextOccurrence` would be a no-op for rules that have generated before,
  /// because the catch-up planner seeds from `lastGeneratedAt` when set.
  Future<void> skipNext(RecurringRule rule) {
    final skipped = recur.dateOnly(rule.nextOccurrence);
    final next = recur.nextOccurrence(skipped, rule.interval, rule.anchorDay);
    return markGenerated(
      rule.id,
      lastGeneratedAt: skipped,
      nextOccurrence: next,
    );
  }

  /// Records a catch-up generation run: advances the rule's watermark
  /// ([lastGeneratedAt]) and its [nextOccurrence] so the next launch resumes
  /// after the last date generated. Merge-write so other fields are untouched.
  Future<void> markGenerated(
    String ruleId, {
    required DateTime lastGeneratedAt,
    required DateTime nextOccurrence,
  }) =>
      refs.recurringRules.doc(ruleId).set({
        'lastGeneratedAt': lastGeneratedAt.toIso8601String(),
        'nextOccurrence': nextOccurrence.toIso8601String(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  Future<String> create(RecurringRule rule) async {
    final ref = rule.id.isEmpty ? refs.recurringRules.doc() : refs.recurringRules.doc(rule.id);
    await ref.set({
      ...rule.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Edits an existing rule in place (merge-write keeps `createdAt`).
  Future<void> update(RecurringRule rule) =>
      refs.recurringRules.doc(rule.id).set({
        ...rule.toMap(),
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  /// Removes the rule itself. Entries it already generated are real
  /// transactions and are left alone (their `recurringRuleId` simply stops
  /// resolving, which no screen depends on).
  Future<void> delete(String ruleId) =>
      refs.recurringRules.doc(ruleId).delete();

  /// Reassigns a blocked rule's source sub-account and clears its attention
  /// state, so generation resumes. Also recomputes the route label.
  Future<void> reassignSource(RecurringRule rule, AccountRef newSource, String routeLabel) =>
      refs.recurringRules.doc(rule.id).set({
        'source': newSource.toMap(),
        'routeLabel': routeLabel,
        'state': RecurringState.enabled.name,
        'reviewState': (rule.mode == RecurringMode.reviewBeforeAdding
                ? RecurrenceReviewState.review
                : RecurrenceReviewState.auto)
            .name,
        'note': null,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

}

/// Persists tag create/edit/archive/delete/reorder.
class TagWriter {
  TagWriter(this.refs);
  final FirestoreRefs refs;

  Future<String> create(Tag tag) async {
    final ref = tag.id.isEmpty ? refs.tags.doc() : refs.tags.doc(tag.id);
    await ref.set({
      ...tag.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  Future<void> update(String id, Map<String, dynamic> fields) => refs.tags.doc(id).set({
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

  Future<void> archive(String id) => update(id, {'archived': true});

  /// Renames a tag; also refreshes an auto-derived single-letter glyph (emoji
  /// icons are preserved).
  Future<void> rename(Tag tag, String newName) {
    final fields = <String, dynamic>{'name': newName};
    final icon = tag.icon;
    if (icon == null || icon.length == 1) {
      fields['icon'] = newName.isEmpty ? null : newName[0].toUpperCase();
    }
    return update(tag.id, fields);
  }

  /// Persists a new tag order by writing each tag's `sortOrder`.
  Future<void> reorder(List<Tag> ordered) async {
    for (var i = 0; i < ordered.length; i++) {
      if (ordered[i].sortOrder != i) await update(ordered[i].id, {'sortOrder': i});
    }
  }

  Future<void> delete(String id) => refs.tags.doc(id).delete();
}
