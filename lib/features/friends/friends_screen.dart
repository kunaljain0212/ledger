import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/money/money.dart';
import '../../core/money/money_formatter.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/shared_providers.dart';
import '../../data/firestore/shared_writer.dart';
import '../../domain/shared/balance_math.dart';
import '../../domain/shared/shared_models.dart';
import '../../widgets/async.dart';
import '../../widgets/common.dart';
import 'friends_ui.dart';

/// Friends overview (PRD screen 1): per-friend net balances, totals header,
/// incoming requests, and entry points to add a friend or a shared expense.
/// Data is pulled fresh on entry (no notifications) and pull-to-refresh.
class FriendsScreen extends ConsumerStatefulWidget {
  const FriendsScreen({super.key});

  @override
  ConsumerState<FriendsScreen> createState() => _FriendsScreenState();
}

class _FriendsScreenState extends ConsumerState<FriendsScreen> {
  @override
  void initState() {
    super.initState();
    // Fresh pull whenever this screen mounts.
    Future.microtask(() => ref.invalidate(sharedLedgerProvider));
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(sharedUserProvider);
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SafeArea(
        bottom: false,
        child: me == null ? const _SignInGate() : _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final async = ref.watch(sharedLedgerProvider);
    final me = ref.watch(sharedUserProvider)!;
    return Column(
      children: [
        // Visible whenever the list is being refetched — including the silent
        // refresh on entry, so balances never change without explanation.
        RefreshBar(active: async.isLoading),
        Expanded(
          child: RefreshIndicator(
            color: AppColors.green,
            onRefresh: () => refreshSharedLedger(ref),
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(Insets.xl, 12, Insets.xl, 120),
              children: [
                const BackHeaderInline(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Friends', style: AppType.screenTitle),
                    _addFriendButton(context),
                  ],
                ),
                const SizedBox(height: Insets.lg),
                async.when(
                  loading: () => const _FriendsSkeleton(),
                  error: (e, _) => _errorCard('$e'),
                  data: (ledger) => _loaded(context, ledger, me),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _loaded(BuildContext context, SharedLedger ledger, SharedUser me) {
    final pairs = [
      for (final c in ledger.connections)
        (c, friendBalances(
          myUid: me.uid,
          friendUid: c.otherUid(me.uid),
          expenses: ledger.expenses,
          settlements: ledger.settlements,
        )),
    ];

    var owedToMe = 0, iOwe = 0; // INR aggregate for the header
    for (final (_, bals) in pairs) {
      for (final b in bals) {
        if (b.currency != Money.ledgerCurrency) continue;
        if (b.netMinor > 0) owedToMe += b.netMinor;
        if (b.netMinor < 0) iOwe += -b.netMinor;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ledger.incomingInvites.isNotEmpty)
          _requests(context, ledger.incomingInvites),
        _totalsCard(owedToMe, iOwe),
        const SizedBox(height: Insets.section),
        if (ledger.connections.isEmpty)
          _empty()
        else ...[
          const SectionHeader('People'),
          SurfaceCard(
            clip: true,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < pairs.length; i++)
                  _friendRow(context, pairs[i].$1, pairs[i].$2, me,
                      divider: i != pairs.length - 1),
              ],
            ),
          ),
        ],
        const SizedBox(height: Insets.section),
        if (ledger.sentInvites.where((s) => s.status == InvitationStatus.pending).isNotEmpty)
          _sentInvites(context, ledger.sentInvites),
      ],
    );
  }

  Widget _totalsCard(int owedToMe, int iOwe) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 18),
        decoration: BoxDecoration(
          color: AppColors.inkCard,
          borderRadius: BorderRadius.circular(Radii.heroCard),
        ),
        child: Row(
          children: [
            _totalCol('Owed to you', Money(owedToMe), AppColors.greenOnInk),
            Container(width: 1, height: 40, color: Colors.white.withValues(alpha: .1)),
            _totalCol('You owe', Money(iOwe), AppColors.terracottaOnInk),
          ],
        ),
      );

  // Same column geometry as the Home screen's Friends card: the 12pt inset on
  // each side keeps the divider from crowding the label and the amount.
  Widget _totalCol(String label, Money m, Color color) => Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label.toUpperCase(),
                  style: AppType.sans(10.5,
                      color: Colors.white.withValues(alpha: .55),
                      weight: FontWeight.w500,
                      letterSpacing: .5)),
              const SizedBox(height: 6),
              Text(MoneyFormatter.magnitude(m),
                  style: AppType.sans(19, weight: FontWeight.w600, color: color, numeric: true)),
            ],
          ),
        ),
      );

  Widget _friendRow(BuildContext context, Connection c, List<FriendBalance> bals,
      SharedUser me, {required bool divider}) {
    final friendUid = c.otherUid(me.uid);
    final name = c.displayName(friendUid);
    final primary = bals.isEmpty
        ? FriendBalance(currency: Money.ledgerCurrency, netMinor: 0)
        : bals.first;
    final disputed = bals.any((b) => b.disputedMinor != 0);
    return InkWell(
      onTap: () => context.push('/friends/${c.id}'),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          border: divider
              ? const Border(bottom: BorderSide(color: AppColors.hairline))
              : null,
        ),
        child: Row(
          children: [
            FriendAvatar(name),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: AppType.rowTitle),
                  const SizedBox(height: 2),
                  Text(c.profileOf(friendUid)?.email ?? '',
                      style: AppType.rowMeta,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                BalanceLine(primary, name),
                if (disputed)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: StatusChip('Needs review',
                        bg: AppColors.amberTintBg, fg: AppColors.amberText),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _requests(BuildContext context, List<Invitation> invites) => Padding(
        padding: const EdgeInsets.only(bottom: Insets.section),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SectionHeader('Requests'),
            for (final inv in invites)
              SurfaceCard(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    FriendAvatar(inv.fromName.isEmpty ? inv.fromEmail : inv.fromName),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              inv.fromName.isEmpty ? inv.fromEmail : inv.fromName,
                              style: AppType.rowTitle),
                          Text('wants to connect · ${inv.fromEmail}',
                              style: AppType.rowMeta,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                    BusyButton(
                      label: 'Accept',
                      color: AppColors.green,
                      expand: false,
                      height: 32,
                      fontSize: 12.5,
                      onTap: () async {
                        await ref.read(sharedWriterProvider)!.acceptInvitation(inv);
                        await refreshSharedLedger(ref);
                      },
                    ),
                    const SizedBox(width: 6),
                    BusyButton(
                      label: 'Decline',
                      outline: true,
                      expand: false,
                      height: 32,
                      fontSize: 12.5,
                      onTap: () async {
                        await ref.read(sharedWriterProvider)!.declineInvitation(inv.id);
                        await refreshSharedLedger(ref);
                      },
                    ),
                  ],
                ),
              ),
          ],
        ),
      );

  Widget _sentInvites(BuildContext context, List<Invitation> sent) {
    final pending =
        sent.where((s) => s.status == InvitationStatus.pending).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader('Invitations sent'),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (var i = 0; i < pending.length; i++)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    border: i != pending.length - 1
                        ? const Border(bottom: BorderSide(color: AppColors.hairline))
                        : null,
                  ),
                  child: Row(children: [
                    Expanded(
                        child: Text(pending[i].toEmailLower, style: AppType.rowTitle)),
                    StatusChip('Invited',
                        bg: AppColors.fill, fg: AppColors.textSecondary),
                    const SizedBox(width: 10),
                    BusyTextAction(
                      label: 'Revoke',
                      color: AppColors.terracotta,
                      onTap: () async {
                        await ref.read(sharedWriterProvider)!
                            .revokeInvitation(pending[i].id);
                        await refreshSharedLedger(ref);
                      },
                    ),
                  ]),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _addFriendButton(BuildContext context) => GestureDetector(
        onTap: () => _showAddFriend(context),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.inkCard,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Text('+ Add friend',
              style: AppType.sans(12.5,
                  weight: FontWeight.w600, color: AppColors.textOnInk)),
        ),
      );

  Future<void> _showAddFriend(BuildContext context) async {
    final ctrl = TextEditingController();
    String? error;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.canvas,
      barrierColor: AppColors.scrim,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.sheet))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
            left: 20, right: 20, top: 20,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 24),
        child: StatefulBuilder(
          builder: (ctx, setSheet) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Add a friend',
                  style: AppType.sans(16, weight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(
                  'Enter their email. They connect once they accept — you never learn whether the email is registered.',
                  style: AppType.sans(12, color: AppColors.textSecondary, height: 1.5)),
              const SizedBox(height: 16),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.emailAddress,
                style: AppType.sans(15),
                decoration: InputDecoration(
                  hintText: 'friend@email.com',
                  errorText: error,
                  filled: true,
                  fillColor: AppColors.surface,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Radii.field),
                      borderSide: const BorderSide(color: AppColors.hairline)),
                  enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Radii.field),
                      borderSide: const BorderSide(color: AppColors.hairline)),
                ),
              ),
              const SizedBox(height: 16),
              BusyButton(
                label: 'Send invitation',
                color: AppColors.green,
                onTap: () async {
                  try {
                    await ref.read(sharedWriterProvider)!
                        .sendInvitation(ctrl.text);
                    await refreshSharedLedger(ref);
                    if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    setSheet(() => error = e is ArgumentError
                        ? e.message.toString()
                        : 'Could not send invitation');
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty() => Padding(
        padding: const EdgeInsets.only(top: 24),
        child: Column(children: [
          Text('No friends yet',
              style: AppType.sans(15, weight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
              'Invite someone by email to split expenses and keep a running balance.',
              textAlign: TextAlign.center,
              style: AppType.sans(12.5, color: AppColors.textSecondary, height: 1.5)),
        ]),
      );

  Widget _errorCard(String msg) => SurfaceCard(
        padding: const EdgeInsets.all(16),
        child: Text('Couldn\'t load: $msg',
            style: AppType.sans(12.5, color: AppColors.terracottaText)),
      );
}

/// First-load placeholder mirroring the loaded layout (totals hero + people).
class _FriendsSkeleton extends StatelessWidget {
  const _FriendsSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppColors.inkCard,
            borderRadius: BorderRadius.circular(Radii.heroCard),
          ),
          child: Row(
            children: const [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ShimmerBox(width: 80, height: 10, onInk: true),
                    SizedBox(height: 8),
                    ShimmerBox(width: 110, height: 20, onInk: true),
                  ],
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ShimmerBox(width: 70, height: 10, onInk: true),
                    SizedBox(height: 8),
                    ShimmerBox(width: 100, height: 20, onInk: true),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Insets.section),
        const SectionHeader('People'),
        SurfaceCard(
          clip: true,
          padding: EdgeInsets.zero,
          child: const ShimmerRows(rows: 3),
        ),
      ],
    );
  }
}

/// A slim inline back-to-More affordance (Friends is pushed from More).
class BackHeaderInline extends StatelessWidget {
  const BackHeaderInline({super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: GestureDetector(
          onTap: () => context.canPop() ? context.pop() : context.go('/'),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Text('‹',
                style: TextStyle(fontSize: 17, height: 1, color: AppColors.green)),
            const SizedBox(width: 5),
            Text('Back',
                style: AppType.sans(14,
                    weight: FontWeight.w500, color: AppColors.green)),
          ]),
        ),
      );
}

class _SignInGate extends StatelessWidget {
  const _SignInGate();
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(Insets.xl),
        child: Column(children: [
          const BackHeaderInline(),
          const SizedBox(height: 40),
          Text('Friends needs an email',
              style: AppType.sans(17, weight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
              'Link a Google or email account (under More → Account) so friends can invite you and settle up.',
              textAlign: TextAlign.center,
              style: AppType.sans(13, color: AppColors.textSecondary, height: 1.6)),
        ]),
      );
}
