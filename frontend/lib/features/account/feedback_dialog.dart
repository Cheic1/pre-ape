/// «Segnala un problema»: un messaggio breve che arriva all'amministratore
/// (`POST /feedback`) con la schermata e la pratica in cui ci si trova.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/services/api_client.dart';

const appVersion = '1.1.0+dev';

/// Apre il dialogo; restituisce true se la segnalazione è stata inviata.
Future<bool> showFeedbackDialog(
  BuildContext context, {
  String? screen,
  String? surveyId,
}) async {
  final sent = await showDialog<bool>(
    context: context,
    builder: (_) => FeedbackDialog(screen: screen, surveyId: surveyId),
  );
  if (sent == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Grazie! Segnalazione inviata.'),
      backgroundColor: AppColors.primaryDark,
    ));
  }
  return sent == true;
}

class FeedbackDialog extends ConsumerStatefulWidget {
  const FeedbackDialog({super.key, this.screen, this.surveyId});

  final String? screen;
  final String? surveyId;

  @override
  ConsumerState<FeedbackDialog> createState() => _FeedbackDialogState();
}

class _FeedbackDialogState extends ConsumerState<FeedbackDialog> {
  final _text = TextEditingController();
  String _category = 'problema';
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final message = _text.text.trim();
    if (message.length < 3) {
      setState(() => _error = 'Scrivi almeno qualche parola.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref.read(apiClientProvider).sendFeedback(
            message: message,
            category: _category,
            context: widget.screen,
            surveyId: widget.surveyId,
            appVersion: appVersion,
          );
      if (mounted) Navigator.of(context).pop(true);
    } on UnauthorizedException {
      if (mounted) Navigator.of(context).pop(false);
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _error = e.statusCode == 429
            ? 'Troppe segnalazioni oggi: riprova domani.'
            : e.statusCode == 0
                ? 'Server non raggiungibile.'
                : 'Invio non riuscito (${e.statusCode}).');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('feedback_dialog'),
      title: const Text('Segnala un problema'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'problema', label: Text('Problema')),
                ButtonSegment(value: 'idea', label: Text('Idea')),
                ButtonSegment(value: 'altro', label: Text('Altro')),
              ],
              selected: {_category},
              onSelectionChanged: (s) => setState(() => _category = s.first),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('feedback_text'),
              controller: _text,
              autofocus: true,
              minLines: 4,
              maxLines: 8,
              maxLength: 4000,
              decoration: InputDecoration(
                hintText: _category == 'idea'
                    ? 'Cosa ti servirebbe?'
                    : 'Cosa è successo? Cosa ti aspettavi?',
              ),
            ),
            if (widget.screen != null)
              Text('Schermata: ${widget.screen}', style: AppTextStyles.bodySmall),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!,
                  style: AppTextStyles.bodyMedium.copyWith(color: AppColors.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.of(context).pop(false),
          child: const Text('Annulla'),
        ),
        FilledButton(
          key: const ValueKey('feedback_send'),
          onPressed: _sending ? null : _send,
          child: const Text('Invia'),
        ),
      ],
    );
  }
}
