import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import '../../data/providers.dart';
import '../../domain/models/tag.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import '../../widgets/sheets.dart';

/// Tags — categorisation that survives renaming, merging and deletion. Reads the
/// user's live tags; create/rename/archive/delete/reorder persist via
/// [TagWriter]. Usage counts are computed from the real transactions.
class TagsScreen extends ConsumerStatefulWidget {
  const TagsScreen({super.key});

  @override
  ConsumerState<TagsScreen> createState() => _TagsScreenState();
}

class _TagsScreenState extends ConsumerState<TagsScreen> {
  bool _reordering = false;
  bool _creating = false;

  /// Id of the tag whose write is in flight, so its row shows a spinner and
  /// refuses a second tap.
  String? _busyTagId;

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message, style: AppType.sans(13, color: AppColors.textOnInk)),
      backgroundColor: AppColors.inkCard,
      behavior: SnackBarBehavior.floating,
    ));
  }

  void _notSignedIn() => _snack("Not signed in — changes can't be saved.");

  Future<void> _create(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.canvas,
        title: Text('New tag', style: AppType.sans(16, weight: FontWeight.w600)),
        content: TextField(
          controller: controller,
          autofocus: true,
          cursorColor: AppColors.green,
          decoration: const InputDecoration(hintText: 'Tag name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Create')),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final writer = ref.read(tagWriterProvider);
    if (writer == null) {
      _notSignedIn();
      return;
    }
    final tags = ref.read(ledgerRepositoryProvider).tags;
    setState(() => _creating = true);
    try {
      await writer.create(Tag(
        id: '',
        name: name,
        icon: name[0].toUpperCase(),
        sortOrder: tags.length,
      ));
    } catch (_) {
      _snack("Couldn't create the tag — nothing was saved.");
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _manage(BuildContext context, WidgetRef ref, Tag tag, int usage) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.canvas,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 16),
          Text(tag.name, style: AppType.sans(16, weight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text('$usage transaction${usage == 1 ? '' : 's'}',
              style: AppType.sans(12, color: AppColors.textTertiary)),
          const SizedBox(height: 12),
          ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Rename'),
              onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: const Text('Archive'),
              onTap: () => Navigator.pop(ctx, 'archive')),
          if (!tag.isProtected && usage == 0)
            ListTile(
                leading: const Icon(Icons.delete_outline, color: AppColors.terracotta),
                title: const Text('Delete', style: TextStyle(color: AppColors.terracotta)),
                onTap: () => Navigator.pop(ctx, 'delete')),
          const SizedBox(height: 12),
        ]),
      ),
    );
    if (action == null) return;
    final writer = ref.read(tagWriterProvider);
    if (writer == null && action != 'rename') {
      _notSignedIn();
      return;
    }
    if (action == 'rename') {
      if (context.mounted) await _rename(context, ref, tag);
      return;
    }
    setState(() => _busyTagId = tag.id);
    try {
      if (action == 'archive') await writer?.archive(tag.id);
      if (action == 'delete') await writer?.delete(tag.id);
    } catch (_) {
      _snack("Couldn't $action the tag — nothing was changed.");
    } finally {
      if (mounted) setState(() => _busyTagId = null);
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, Tag tag) async {
    final controller = TextEditingController(text: tag.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.canvas,
        title: Text('Rename tag', style: AppType.sans(16, weight: FontWeight.w600)),
        content: TextField(
          controller: controller,
          autofocus: true,
          cursorColor: AppColors.green,
          decoration: const InputDecoration(hintText: 'Tag name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: const Text('Save')),
        ],
      ),
    );
    if (name == null || name.isEmpty || name == tag.name) return;
    final writer = ref.read(tagWriterProvider);
    if (writer == null) {
      _notSignedIn();
      return;
    }
    setState(() => _busyTagId = tag.id);
    try {
      await writer.rename(tag, name);
    } catch (_) {
      _snack("Couldn't rename the tag — nothing was changed.");
    } finally {
      if (mounted) setState(() => _busyTagId = null);
    }
  }

  Future<void> _onReorder(List<Tag> tags, int oldIndex, int newIndex) async {
    final writer = ref.read(tagWriterProvider);
    if (writer == null) {
      _notSignedIn();
      return;
    }
    final reordered = [...tags];
    if (newIndex > oldIndex) newIndex -= 1;
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);
    try {
      await writer.reorder(reordered);
    } catch (_) {
      _snack("Couldn't save the new order.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(ledgerRepositoryProvider);
    final tags = repo.tags;

    if (_reordering) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            BackHeader(
                label: 'Tags',
                trailing: 'Done',
                onTrailingTap: () => setState(() => _reordering = false)),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Row(children: [
                Expanded(
                    child: Text('Drag to reorder',
                        style: AppType.sans(12, color: AppColors.textTertiary))),
              ]),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ReorderableListView(
                padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 40),
                onReorder: (o, n) => _onReorder(tags, o, n),
                children: [
                  for (final tag in tags)
                    Padding(
                      key: ValueKey(tag.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: SurfaceCard(
                        radius: Radii.field,
                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
                        child: Row(children: [
                          GlyphBadge(glyph: tag.glyph, tone: tag.colorTone, size: 32, fontSize: 13),
                          const SizedBox(width: 11),
                          Expanded(child: Text(tag.name, style: AppType.sans(13.5, weight: FontWeight.w500))),
                          const Icon(Icons.drag_handle, size: 20, color: AppColors.textTertiary),
                        ]),
                      ),
                    ),
                ],
              ),
            ),
          ]),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 40),
          children: [
            BackHeader(
                label: 'More',
                trailing: tags.length > 1 ? 'Reorder' : null,
                onTrailingTap: tags.length > 1 ? () => setState(() => _reordering = true) : null),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Tags', style: AppType.screenTitle),
                const SizedBox(height: 5),
                // "0 tags" would be a lie while the ledger is still loading.
                if (!repo.loaded)
                  const ShimmerBox(width: 240, height: 12)
                else
                  Text(
                      '${tags.length} tag${tags.length == 1 ? '' : 's'} · every tag carries an icon and label, so colour is never the only cue.',
                      style: AppType.sans(12, height: 1.5, color: AppColors.textTertiary)),
              ]),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
              child: Column(children: [
                if (!repo.loaded) ...[
                  const ShimmerRows(rows: 5),
                  const SizedBox(height: 8),
                ] else
                  for (final tag in tags) ...[
                    _TagRow(
                      tag: tag,
                      usage: repo.tagUsageCount(tag.id),
                      busy: _busyTagId == tag.id,
                      onTap: _busyTagId != null
                          ? null
                          : () => _manage(context, ref, tag, repo.tagUsageCount(tag.id)),
                    ),
                    const SizedBox(height: 8),
                  ],
                GestureDetector(
                  onTap: _creating ? null : () => _create(context, ref),
                  child: Container(
                    padding: const EdgeInsets.all(13),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Radii.field),
                      border: Border.all(color: AppColors.hairlineStrong),
                    ),
                    child: _creating
                        ? const SizedBox(
                            width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green))
                        : Text('+ Create tag',
                            style: AppType.sans(12.5, weight: FontWeight.w500, color: AppColors.green)),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppColors.amberTintBg,
                    borderRadius: BorderRadius.circular(Radii.field),
                    border: Border.all(color: AppColors.amber.withValues(alpha: .2)),
                  ),
                  child: Text(
                    'A tag can be deleted only when no transactions use it. Tags in use can be archived instead — archived tags keep their label on old transactions.',
                    style: AppType.sans(11.5, height: 1.5, color: AppColors.amberText),
                  ),
                ),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _TagRow extends StatelessWidget {
  const _TagRow({required this.tag, required this.usage, required this.onTap, this.busy = false});
  final Tag tag;
  final int usage;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SurfaceCard(
        radius: Radii.field,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
        child: Row(children: [
          GlyphBadge(glyph: tag.glyph, tone: tag.colorTone, size: 32, fontSize: 13),
          const SizedBox(width: 11),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tag.name, style: AppType.sans(13.5, weight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text('$usage use${usage == 1 ? '' : 's'}${tag.isDefault ? ' · default' : ''}',
                  style: AppType.rowMeta),
            ]),
          ),
          if (busy)
            const SizedBox(
                width: 14, height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.green))
          else
            const Text('›', style: TextStyle(fontSize: 16, color: Color(0xFFC6C9BE))),
        ]),
      ),
    );
  }
}
