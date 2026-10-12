import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';

/// Returns the trimmed optional reason, an empty string when confirmed without
/// one, or null when the user dismisses the sheet.
Future<String?> showShareDisputeSheet(
  BuildContext context, {
  required String friendName,
}) => showModalBottomSheet<String>(
  context: context,
  backgroundColor: AppColors.canvas,
  barrierColor: AppColors.scrim,
  isScrollControlled: true,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet)),
  ),
  builder: (_) => _ShareDisputeSheet(friendName: friendName),
);

class _ShareDisputeSheet extends StatefulWidget {
  const _ShareDisputeSheet({required this.friendName});

  final String friendName;

  @override
  State<_ShareDisputeSheet> createState() => _ShareDisputeSheetState();
}

class _ShareDisputeSheetState extends State<_ShareDisputeSheet> {
  final _noteController = TextEditingController();

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      Insets.xl,
      Insets.xl,
      Insets.xl,
      MediaQuery.viewInsetsOf(context).bottom + Insets.xl,
    ),
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Dispute your share?',
            style: AppType.sans(17, weight: FontWeight.w600),
          ),
          const SizedBox(height: Insets.sm),
          Text(
            'Your share is removed from the balance with '
            '${widget.friendName} and from your spending until you '
            'withdraw the dispute.',
            style: AppType.sans(
              12.5,
              height: 1.45,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: Insets.lg),
          TextField(
            key: const Key('share-dispute-note'),
            controller: _noteController,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            style: AppType.sans(14),
            decoration: InputDecoration(
              labelText: 'Reason (optional)',
              hintText: 'Help your friend understand what looks wrong',
              filled: true,
              fillColor: AppColors.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.field),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Radii.field),
                borderSide: const BorderSide(color: AppColors.hairline),
              ),
            ),
          ),
          const SizedBox(height: Insets.lg),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.amber,
                foregroundColor: AppColors.textOnInk,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.button),
                ),
                textStyle: AppType.sans(13.5, weight: FontWeight.w600),
              ),
              onPressed: () =>
                  Navigator.pop(context, _noteController.text.trim()),
              child: const Text('Dispute share'),
            ),
          ),
        ],
      ),
    ),
  );
}
