import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../data/firestore/firebase_providers.dart';
import 'add_transaction_screen.dart';
import 'voice_capture_screen.dart';

/// Push-to-talk overlay: shown while the bottom-bar mic is held. Recording
/// starts on press ([initState]) and ends when the parent flips [released] on
/// finger-up. A floating card in the upper area shows the live transcript so
/// the user never leaves the page they're on; on release it parses and routes
/// to the same destinations as the full-screen capture.
class PushToTalkPanel extends ConsumerStatefulWidget {
  const PushToTalkPanel(
      {super.key, required this.released, required this.onClose});

  /// Flipped true by the parent when the mic button is released.
  final bool released;

  /// Removes this overlay from the tree.
  final VoidCallback onClose;

  @override
  ConsumerState<PushToTalkPanel> createState() => _PushToTalkPanelState();
}

enum _P { listening, thinking, error }

class _PushToTalkPanelState extends ConsumerState<PushToTalkPanel>
    with SingleTickerProviderStateMixin {
  final SpeechToText _stt = SpeechToText();
  late final AnimationController _pulse =
      AnimationController(vsync: this, duration: const Duration(seconds: 1))
        ..repeat(reverse: true);

  _P _phase = _P.listening;
  String _words = '';
  String? _error;
  bool _finished = false;
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didUpdateWidget(PushToTalkPanel old) {
    super.didUpdateWidget(old);
    if (!old.released && widget.released) _finish();
  }

  @override
  void dispose() {
    _pulse.dispose();
    _stt.stop();
    super.dispose();
  }

  Future<void> _start() async {
    final ok = await _stt.initialize(onError: (_) => _fail());
    if (!ok) return _fail();
    _listening = true;
    // If the finger came up before the engine was ready, wrap up now.
    if (widget.released) return _finish();
    await _stt.listen(
      onResult: (r) => setState(() => _words = r.recognizedWords),
      // Release drives the stop, so keep the window wide and never auto-cut on
      // a pause — the user controls start and end.
      // ponytail: engine may still self-stop at listenFor; long enough for a
      // spoken expense — add restart-on-status if users hit the ceiling.
      listenOptions: SpeechListenOptions(
        listenFor: const Duration(seconds: 120),
        pauseFor: const Duration(seconds: 120),
        cancelOnError: true,
      ),
    );
  }

  void _fail() {
    if (!mounted) return;
    setState(() {
      _phase = _P.error;
      _error = 'Mic error — check microphone permission.';
    });
  }

  Future<void> _finish() async {
    if (_finished) return;
    _finished = true;
    if (_listening) await _stt.stop();
    final transcript = _words.trim();
    if (transcript.isEmpty) {
      widget.onClose();
      return;
    }
    setState(() => _phase = _P.thinking);
    try {
      final outcome = await runVoiceParse(ref, transcript);
      if (!mounted) return;
      switch (outcome) {
        case VoiceSplit(:final connectionId, :final prefill):
          context.push('/friends/$connectionId/add-expense', extra: prefill);
        case VoiceAutoSplit():
          final se = await createVoiceSplit(ref, outcome);
          if (!mounted) break;
          if (se == null) {
            context.push('/friends/${outcome.connection.id}/add-expense',
                extra: reviewPrefillFor(outcome));
          } else {
            context.push('/txn/t_se_${se.id}');
          }
        case VoiceReview(:final txn):
          context.push('/add', extra: AddTransactionArgs(template: txn));
        case VoiceAutoCreate(:final txn):
          final writer = ref.read(transactionWriterProvider);
          if (writer == null) {
            context.push('/add', extra: AddTransactionArgs(template: txn));
          } else {
            await writer.create(txn);
            // Open the saved transaction's detail screen (same as tapping it
            // in Activity) rather than a fleeting snackbar.
            if (mounted) context.push('/txn/${txn.id}');
          }
      }
      widget.onClose();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _phase = _P.error;
        _error = "Couldn't read that — try again.";
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Error is dismissible by tap; otherwise the barrier just dims the page so
    // the card reads as foreground without hiding what's underneath.
    return Positioned.fill(
      child: Stack(children: [
        GestureDetector(
          onTap: _phase == _P.error ? widget.onClose : null,
          child: Container(color: const Color(0x33000000)),
        ),
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.all(Insets.lg),
              child: _card(),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _card() {
    final listening = _phase == _P.listening;
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 160),
      padding: const EdgeInsets.symmetric(horizontal: Insets.xl, vertical: 24),
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.hairline),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: .12),
              blurRadius: 24,
              offset: const Offset(0, 8)),
        ],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _indicator(),
        const SizedBox(height: 16),
        Text(
          switch (_phase) {
            _P.listening => 'Listening…',
            _P.thinking => 'Reading that…',
            _P.error => 'Something went wrong',
          },
          style: AppType.sans(15, weight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          _error ??
              (_words.isEmpty
                  ? (listening ? 'Keep holding, then release' : '')
                  : _words),
          textAlign: TextAlign.center,
          style: AppType.sans(13.5,
              color: _error != null
                  ? AppColors.terracottaText
                  : (_words.isEmpty
                      ? AppColors.textTertiary
                      : AppColors.textPrimary)),
        ),
      ]),
    );
  }

  Widget _indicator() {
    if (_phase == _P.thinking) {
      return const SizedBox(
        width: 40,
        height: 40,
        child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.green),
      );
    }
    final error = _phase == _P.error;
    // Listening: a mic that pulses a soft ring so the hold reads as active.
    return AnimatedBuilder(
      animation: _pulse,
      builder: (_, child) => Container(
        width: 64,
        height: 64,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: (error ? AppColors.terracottaText : AppColors.green)
              .withValues(alpha: error ? .12 : .10 + .12 * _pulse.value),
        ),
        child: child,
      ),
      child: Icon(error ? Icons.mic_off : Icons.mic,
          size: 28, color: error ? AppColors.terracottaText : AppColors.green),
    );
  }
}
