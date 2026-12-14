/// «Il mio studio»: intestazione del report per il cliente (nome dello studio,
/// tecnico, iscrizione all'albo, contatti, P.IVA e logo), salvata sul server.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_spacing.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/onboarding/media_rules.dart';
import 'package:pre_ape/features/onboarding/web_media_encoder_stub.dart'
    if (dart.library.js_interop) 'package:pre_ape/features/onboarding/web_media_encoder_web.dart';
import 'package:pre_ape/features/web/web_file_picker_stub.dart'
    if (dart.library.js_interop) 'package:pre_ape/features/web/web_file_picker.dart';
import 'package:pre_ape/models/account.dart';
import 'package:pre_ape/services/api_client.dart';

/// Picker del logo (iniettabile nei test): data-URL dell'immagine scelta.
typedef LogoPicker = Future<String?> Function();

Future<String?> _defaultLogoPicker() async {
  final picked = await pickImageFiles();
  if (picked == null || picked.isEmpty) return null;
  // Lato lungo 600 px e ~280 KB: abbastanza per la stampa, leggero da salvare.
  return encodePhotoDataUrl(picked.first.dataUrl,
      maxSide: 600, quality: 0.9, maxBytes: 280000);
}

class StudioPage extends ConsumerStatefulWidget {
  const StudioPage({super.key, this.pickLogo});

  final LogoPicker? pickLogo;

  @override
  ConsumerState<StudioPage> createState() => _StudioPageState();
}

class _StudioPageState extends ConsumerState<StudioPage> {
  final _fields = <String, TextEditingController>{
    for (final k in _labels.keys) k: TextEditingController(),
  };
  String? _logo;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  static const _labels = {
    'studio_nome': ('Nome dello studio', 'Studio Tecnico Rossi'),
    'tecnico': ('Tecnico', 'Geom. Mario Rossi'),
    'albo': ('Iscrizione all\'albo', 'Collegio dei Geometri di Pavia n. 1234'),
    'indirizzo': ('Indirizzo dello studio', 'Via Roma 1, 27100 Pavia'),
    'telefono': ('Telefono', '0382 123456'),
    'email': ('Email', 'studio@esempio.it'),
    'piva': ('Partita IVA', '01234567890'),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await ref.read(apiClientProvider).getStudio();
      if (!mounted) return;
      final json = p.toJson();
      for (final e in _fields.entries) {
        e.value.text = (json[e.key] as String?) ?? '';
      }
      setState(() => _logo = p.logo);
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = 'Profilo non disponibile: ${e.message}');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  StudioProfile _profile() {
    final json = <String, dynamic>{
      for (final e in _fields.entries) e.key: e.value.text,
      'logo': _logo,
    };
    return StudioProfile.fromJson(json);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(apiClientProvider).saveStudio(_profile());
      messenger.showSnackBar(const SnackBar(
        content: Text('Dati dello studio salvati: compariranno nel report'),
        backgroundColor: AppColors.primaryDark,
      ));
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text(e is ValidationException
            ? 'Controlla i campi: qualcosa è troppo lungo o il logo non è valido'
            : 'Salvataggio non riuscito: ${e.message}'),
        backgroundColor: AppColors.error,
      ));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickLogo() async {
    final logo = await (widget.pickLogo ?? _defaultLogoPicker)();
    if (!mounted) return;
    if (logo == null || !isImageDataUrl(logo) ||
        logo.length > StudioProfile.maxLogoChars) {
      if (logo != null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Logo non valido o troppo grande (PNG o JPEG)'),
          backgroundColor: AppColors.error,
        ));
      }
      return;
    }
    setState(() => _logo = logo);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Il mio studio')),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.md),
              children: [
                Text(
                  'Questi dati compaiono nell\'intestazione del report che '
                  'consegni al cliente. Tutti i campi sono facoltativi.',
                  style: AppTextStyles.bodyMedium,
                ),
                if (_error != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(_error!,
                      style: AppTextStyles.bodyMedium
                          .copyWith(color: AppColors.error)),
                ],
                const SizedBox(height: AppSpacing.md),
                Row(children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: _logo == null
                        ? const Icon(Icons.image_outlined,
                            color: AppColors.textMuted)
                        : Padding(
                            padding: const EdgeInsets.all(6),
                            child: Image.memory(
                              base64Decode(_logo!.split(',').last),
                              key: const ValueKey('studio_logo_preview'),
                              fit: BoxFit.contain,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.broken_image_outlined),
                            ),
                          ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(
                        key: const ValueKey('studio_logo_pick'),
                        onPressed: _pickLogo,
                        icon: const Icon(Icons.upload_outlined, size: 18),
                        label: Text(_logo == null ? 'Carica logo' : 'Cambia logo'),
                      ),
                      if (_logo != null)
                        TextButton(
                          key: const ValueKey('studio_logo_remove'),
                          onPressed: () => setState(() => _logo = null),
                          child: const Text('Rimuovi'),
                        ),
                    ]),
                  ),
                ]),
                const SizedBox(height: AppSpacing.md),
                for (final e in _labels.entries) ...[
                  TextField(
                    key: ValueKey('studio_${e.key}'),
                    controller: _fields[e.key],
                    keyboardType: e.key == 'email'
                        ? TextInputType.emailAddress
                        : e.key == 'telefono'
                            ? TextInputType.phone
                            : TextInputType.text,
                    decoration: InputDecoration(
                      labelText: e.value.$1,
                      hintText: e.value.$2,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                const SizedBox(height: AppSpacing.md),
                FilledButton.icon(
                  key: const ValueKey('studio_save'),
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_outlined),
                  label: const Text('Salva'),
                ),
              ],
            ),
    );
  }
}
