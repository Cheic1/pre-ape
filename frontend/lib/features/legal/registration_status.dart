/// Registrazioni aperte solo quando l'informativa privacy e i termini d'uso
/// sono completi (`complete` di `GET /legal/{doc}`: le variabili `LEGAL_*`
/// del server sono tutte impostate). Finché mancano, nessuno deve poter
/// accettare un testo con "[da completare: …]": la pagina di login nasconde
/// "Registrati gratis". Torna disponibile da sola appena i dati ci sono.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/models/legal.dart';

/// True se privacy e termini sono completi; false se incompleti o se il
/// server non risponde (nel dubbio la registrazione resta chiusa).
final registrationOpenProvider = FutureProvider<bool>((ref) async {
  final api = ref.watch(apiClientProvider);
  try {
    final docs = await Future.wait([
      api.getLegalDocument(LegalDoc.privacy),
      api.getLegalDocument(LegalDoc.termini),
    ]);
    return docs.every((d) => d.complete);
  } catch (_) {
    return false;
  }
});
