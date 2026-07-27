import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_spacing.dart';
import '../core/theme/app_typography.dart';
import 'common.dart';

/// The design's centred confirm dialog (pop-in). Returns true if the user
/// confirms. [destructive] paints the CTA terracotta; otherwise ink.
Future<bool> showLedgerConfirm(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  String keepLabel = 'Keep it',
  bool destructive = true,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierColor: AppColors.scrim,
    builder: (ctx) => Dialog(
      backgroundColor: AppColors.canvas,
      insetPadding: const EdgeInsets.all(28),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.heroCard)),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: AppType.sans(16, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(body, style: AppType.sans(12.5, height: 1.6, color: AppColors.textSecondary)),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              child: GestureDetector(
                onTap: () => Navigator.of(ctx).pop(false),
                child: Container(
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: AppColors.fillStrong, borderRadius: BorderRadius.circular(Radii.button)),
                  child: Text(keepLabel,
                      style: AppType.sans(13, weight: FontWeight.w600, color: AppColors.neutralFg)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GestureDetector(
                onTap: () => Navigator.of(ctx).pop(true),
                child: Container(
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      color: destructive ? AppColors.terracotta : AppColors.inkCard,
                      borderRadius: BorderRadius.circular(Radii.button)),
                  child: Text(confirmLabel,
                      style: AppType.sans(13, weight: FontWeight.w600, color: const Color(0xFFF7EFEC))),
                ),
              ),
            ),
          ]),
        ]),
      ),
    ),
  );
  return result ?? false;
}

/// One selectable row in a [showPickerSheet].
class PickerItem {
  const PickerItem({
    required this.id,
    required this.label,
    this.meta = '',
    this.glyph = '•',
    this.tone = const [0xFFEDECE6, 0xFF4C4F47],
  });
  final String id;
  final String label;
  final String meta;
  final String glyph;
  final List<int> tone;
}

/// Bottom sheet picker (tags, accounts). Returns the chosen item id, or null.
///
/// The search field filters [items] live by label/meta. When [onCreate] is
/// supplied, a "Create …" row lets the user add a new entry inline; it is called
/// with the typed query and must return the new item's id (or null to cancel),
/// which becomes the sheet's result.
Future<String?> showPickerSheet(
  BuildContext context, {
  required String title,
  required String searchHint,
  required List<PickerItem> items,
  String? selectedId,
  Future<String?> Function(String query)? onCreate,
  String createNoun = 'item',
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: AppColors.canvas,
    barrierColor: AppColors.scrim,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
      child: _PickerSheet(
        title: title,
        searchHint: searchHint,
        items: items,
        selectedId: selectedId,
        onCreate: onCreate,
        createNoun: createNoun,
      ),
    ),
  );
}

class _PickerSheet extends StatefulWidget {
  const _PickerSheet({
    required this.title,
    required this.searchHint,
    required this.items,
    required this.selectedId,
    required this.onCreate,
    required this.createNoun,
  });
  final String title;
  final String searchHint;
  final List<PickerItem> items;
  final String? selectedId;
  final Future<String?> Function(String query)? onCreate;
  final String createNoun;

  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  String _query = '';
  bool _creating = false;

  Future<void> _create() async {
    if (widget.onCreate == null || _creating) return;
    setState(() => _creating = true);
    final id = await widget.onCreate!(_query.trim());
    if (!mounted) return;
    if (id != null) {
      Navigator.of(context).pop(id);
    } else {
      setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.items
        : widget.items
            .where((it) =>
                it.label.toLowerCase().contains(q) || it.meta.toLowerCase().contains(q))
            .toList();
    final exactMatch = widget.items.any((it) => it.label.toLowerCase() == q);
    final showCreate = widget.onCreate != null && _query.trim().isNotEmpty && !exactMatch;

    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 640),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 10),
          Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.hairlineStrong, borderRadius: BorderRadius.circular(3))),
          Padding(
            padding: const EdgeInsets.fromLTRB(Insets.xl, 12, Insets.xl, 12),
            child: Row(children: [
              Expanded(child: Text(widget.title, style: AppType.sans(16, weight: FontWeight.w600))),
              GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                child: Text('Done',
                    style: AppType.sans(13.5, weight: FontWeight.w500, color: AppColors.green)),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              decoration: BoxDecoration(
                  color: AppColors.fillStrong, borderRadius: BorderRadius.circular(Radii.badge)),
              child: Row(children: [
                const Icon(Icons.search, size: 15, color: AppColors.textQuaternary),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    autofocus: false,
                    onChanged: (v) => setState(() => _query = v),
                    style: AppType.sans(13.5, weight: FontWeight.w500),
                    cursorColor: AppColors.green,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: widget.searchHint,
                      hintStyle: AppType.sans(13, color: AppColors.textQuaternary),
                    ),
                  ),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Insets.xl, 0, Insets.xl, 24),
              children: [
                if (showCreate) ...[
                  GestureDetector(
                    onTap: _create,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      decoration: BoxDecoration(
                        color: AppColors.greenTintBg,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: AppColors.green.withValues(alpha: .3)),
                      ),
                      child: Row(children: [
                        Icon(_creating ? Icons.hourglass_empty : Icons.add,
                            size: 18, color: AppColors.green),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text('Create "${_query.trim()}" ${widget.createNoun}',
                              style: AppType.sans(13.5, weight: FontWeight.w600, color: AppColors.green)),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 7),
                ],
                for (final it in filtered) ...[
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(it.id),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                            color: it.id == widget.selectedId ? AppColors.green : AppColors.hairline),
                      ),
                      child: Row(children: [
                        GlyphBadge(glyph: it.glyph, tone: it.tone, size: 30, fontSize: 12),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(it.label, style: AppType.rowTitle),
                            if (it.meta.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(it.meta, style: AppType.rowMeta),
                            ],
                          ]),
                        ),
                        if (it.id == widget.selectedId)
                          const Text('✓', style: TextStyle(color: AppColors.green, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                  ),
                  const SizedBox(height: 7),
                ],
                if (filtered.isEmpty && !showCreate)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text('No matches', textAlign: TextAlign.center, style: AppType.rowMeta),
                  ),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

/// Standard back header used across pushed detail screens.
class BackHeader extends StatelessWidget {
  const BackHeader({super.key, required this.label, this.trailing, this.onTrailingTap});
  final String label;
  final String? trailing;
  final VoidCallback? onTrailingTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        GestureDetector(
          onTap: () {
            // Pop when there's a back stack; fall back to Home when this screen
            // was opened as a deep-link root (nothing to pop to).
            if (GoRouter.of(context).canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Text('‹', style: TextStyle(fontSize: 17, height: 1, color: AppColors.green)),
            const SizedBox(width: 5),
            Text(label, style: AppType.sans(14, weight: FontWeight.w500, color: AppColors.green)),
          ]),
        ),
        if (trailing != null)
          GestureDetector(
            onTap: onTrailingTap,
            child: Text(trailing!,
                style: AppType.sans(13.5, weight: FontWeight.w500, color: AppColors.green)),
          ),
      ]),
    );
  }
}
