import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_spacing.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/onboarding/address_search.dart';

import 'web_geolocation_stub.dart'
    if (dart.library.js_interop) 'web_geolocation.dart';

/// Ricerca usata dal passo 1 (sostituibile nei test). null = non disponibile.
final addressSearchProvider =
    Provider<Future<List<AddressResult>?> Function(String query)>(
        (_) => forwardGeocode);

/// Mostra gli indirizzi trovati e restituisce quello scelto; null se il
/// tecnico tiene il testo come l'ha scritto.
Future<AddressResult?> showAddressPicker(
  BuildContext context, {
  required String query,
  required List<AddressResult> results,
}) {
  final typed = parseTypedAddress(query);
  final noneInComune = typed.comune != null &&
      !results.any((r) => comuneMatches(typed, r) == true);
  return showDialog<AddressResult>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('address_picker'),
      backgroundColor: AppColors.surface,
      title: const Text('Scegli l\'indirizzo giusto'),
      contentPadding: const EdgeInsets.fromLTRB(
          AppSpacing.md, AppSpacing.sm, AppSpacing.md, 0),
      content: SizedBox(
        width: 480,
        child: ListView(
          shrinkWrap: true,
          children: [
            Text('Hai cercato: $query', style: AppTextStyles.bodySmall),
            if (noneInComune) ...[
              const SizedBox(height: AppSpacing.sm),
              _Warning(
                'Nessun risultato nel comune che hai scritto '
                '(${typed.comune}). Prova con il nome completo della via, oppure '
                'tieni quello che hai scritto e segna il punto sulla mappa.',
                key: const ValueKey('address_none_in_comune'),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            for (final (i, r) in results.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Material(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: InkWell(
                    key: ValueKey('address_result_$i'),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    onTap: () => Navigator.of(ctx).pop(r),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(r.name, style: AppTextStyles.bodyLarge),
                          for (final w in addressWarnings(typed, r)) ...[
                            const SizedBox(height: 4),
                            _Warning(w),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('address_keep_typed'),
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Nessuno: tieni quello che ho scritto'),
        ),
      ],
    ),
  );
}

class _Warning extends StatelessWidget {
  const _Warning(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.warning_amber, size: 16, color: AppColors.warning),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text,
              style: AppTextStyles.bodyMedium
                  .copyWith(color: AppColors.warning)),
        ),
      ],
    );
  }
}
