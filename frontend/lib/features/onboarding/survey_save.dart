import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/services/api_client.dart';

/// Client used by [saveSurvey] and by the CENED card (sheet + .zip). The admin
/// panel overrides it in a nested `ProviderScope` around the wizard so that
/// another user's survey is saved via `PUT /admin/surveys/{id}` and its CENED
/// files come from `/admin/surveys/{id}/cened-*`; everyone else gets
/// [apiClientProvider].
final surveySaveApiProvider =
    Provider<ApiClient>((ref) => ref.watch(apiClientProvider));

/// Saves the wizard to the server and reports the outcome with a SnackBar.
///
/// Returns true on success. On an expired session it goes back to the login
/// screen (the wizard route is popped so the AuthGate underneath is visible).
Future<bool> saveSurvey(
  BuildContext context,
  WidgetRef ref, {
  bool complete = false,
  bool quiet = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  try {
    await ref
        .read(surveyProvider)
        .save(ref.read(surveySaveApiProvider), complete: complete);
    if (!quiet) {
      messenger.showSnackBar(SnackBar(
        content: Text(complete
            ? 'Sopralluogo completato e salvato'
            : 'Bozza salvata'),
        backgroundColor: AppColors.primaryDark,
      ));
    }
    return true;
  } on UnauthorizedException {
    navigator.popUntil((route) => route.isFirst);
    await ref.read(authProvider).handleUnauthorized();
    return false;
  } on ApiException catch (e) {
    if (e.statusCode == 409) {
      if (!context.mounted) return false;
      final choice = await resolveConflict(context, ref);
      if (choice != ConflictChoice.copy || !context.mounted) return false;
      return saveSurvey(context, ref, complete: complete, quiet: quiet);
    }
    messenger.showSnackBar(SnackBar(
      content: Text(_describe(e)),
      backgroundColor: AppColors.error,
      duration: const Duration(seconds: 6),
    ));
    return false;
  }
}

enum ConflictChoice {
  /// Le modifiche diventano una pratica nuova, l'altra resta com'è.
  copy,

  /// Si apre la versione del server, le modifiche si perdono.
  reload,
}

/// La pratica è stata salvata altrove dopo che è stata aperta qui: niente è
/// stato sovrascritto, decide il tecnico. null = decide dopo.
Future<ConflictChoice?> askConflictChoice(BuildContext context,
    {bool allowCopy = true}) {
  return showDialog<ConflictChoice>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('conflict_dialog'),
      backgroundColor: AppColors.surface,
      title: const Text('Pratica modificata altrove'),
      content: Text(
        'Questa pratica è stata salvata da un altro dispositivo o da un\'altra '
        'finestra dopo che l\'hai aperta qui. Non ho sovrascritto niente.'
        '${allowCopy ? '\n\nPuoi salvare le tue modifiche come copia: visure, '
            'planimetrie e altri documenti restano sull\'originale.' : ''}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Decidi dopo'),
        ),
        TextButton(
          key: const ValueKey('conflict_reload'),
          onPressed: () => Navigator.of(ctx).pop(ConflictChoice.reload),
          child: const Text('Apri l\'altra e scarta le mie modifiche'),
        ),
        if (allowCopy)
          FilledButton(
            key: const ValueKey('conflict_copy'),
            onPressed: () => Navigator.of(ctx).pop(ConflictChoice.copy),
            child: const Text('Salva la mia come copia'),
          ),
      ],
    ),
  );
}

/// Chiede cosa fare e applica la scelta al wizard aperto. Restituisce null se
/// il tecnico rimanda o se l'altra versione non si riesce a leggere.
Future<ConflictChoice?> resolveConflict(
    BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  final api = ref.read(surveySaveApiProvider);
  final survey = ref.read(surveyProvider);
  final choice = await askConflictChoice(
    context,
    // Un amministratore non crea pratiche a nome di altri.
    allowCopy: editsOwnSurvey(ref),
  );
  switch (choice) {
    case ConflictChoice.copy:
      survey.continueAsCopy();
    case ConflictChoice.reload:
      try {
        survey.loadFrom(await api.getSurvey(survey.data.surveyId!));
      } on UnauthorizedException {
        navigator.popUntil((route) => route.isFirst);
        await ref.read(authProvider).handleUnauthorized();
        return null;
      } on ApiException catch (e) {
        messenger.showSnackBar(SnackBar(
          content: Text('Non riesco ad aprire l\'altra versione: ${e.message}'),
          backgroundColor: AppColors.error,
        ));
        return null;
      }
    case null:
  }
  return choice;
}

/// False quando un amministratore modifica la pratica di un altro utente
/// ([surveySaveApiProvider] sostituito): niente salvataggio automatico e
/// niente dati di altri sul suo dispositivo.
bool editsOwnSurvey(WidgetRef ref) =>
    identical(ref.read(surveySaveApiProvider), ref.read(apiClientProvider));

String _describe(ApiException e) {
  if (e.statusCode == 0) {
    return 'Server non raggiungibile: i dati restano qui, riprova a salvare '
        'quando torna la connessione.';
  }
  if (e.statusCode == 413) return 'Foto troppo pesanti: rimuovine qualcuna.';
  if (e.statusCode == 422) return 'Dati non validi: ${e.message}';
  return 'Salvataggio non riuscito (${e.statusCode}): ${e.message}';
}
