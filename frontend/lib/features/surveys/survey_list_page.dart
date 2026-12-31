import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pre_ape/core/constants/app_colors.dart';
import 'package:pre_ape/core/constants/app_spacing.dart';
import 'package:pre_ape/core/constants/app_text_styles.dart';
import 'package:pre_ape/features/admin/admin_pages.dart';
import 'package:pre_ape/features/auth/auth_provider.dart';
import 'package:pre_ape/features/legal/terms_gate.dart';
import 'package:pre_ape/features/onboarding/draft_store.dart';
import 'package:pre_ape/features/onboarding/onboarding_page.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/features/onboarding/survey_save.dart';
import 'package:pre_ape/features/widgets/energy_gauge.dart';
import 'package:pre_ape/models/survey.dart';
import 'package:pre_ape/services/api_client.dart';

/// Home dopo il login: elenco dei sopralluoghi del tecnico.
class SurveyListPage extends ConsumerStatefulWidget {
  const SurveyListPage({super.key});

  @override
  ConsumerState<SurveyListPage> createState() => _SurveyListPageState();
}

class _SurveyListPageState extends ConsumerState<SurveyListPage> {
  List<SurveySummary>? _surveys;
  String? _error;
  bool _loading = false;
  bool _opening = false;
  List<SurveyDraft> _drafts = const [];
  String _query = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    await _loadDrafts();
    if (!mounted) return;
    try {
      final rows = await ref.read(apiClientProvider).listSurveys();
      if (!mounted) return;
      setState(() => _surveys = rows);
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.statusCode == 0
          ? 'Server non raggiungibile. Controlla la connessione.'
          : 'Impossibile caricare i sopralluoghi (${e.statusCode}).');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openWizard() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const OnboardingPage()),
    );
    if (mounted) _refresh();
  }

  Future<void> _openAdmin() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AdminUsersPage()),
    );
    if (mounted) _refresh();
  }

  // ── Bozze rimaste su questo dispositivo ─────────────────────────────

  Future<void> _loadDrafts() async {
    final user = ref.read(authProvider).user;
    if (user == null) return;
    final drafts = await ref.read(draftStoreProvider).list(user.id);
    if (mounted) setState(() => _drafts = drafts);
  }

  Future<void> _removeDraft(SurveyDraft draft) async {
    final user = ref.read(authProvider).user;
    if (user == null) return;
    await ref.read(draftStoreProvider).remove(user.id, draft.id);
    await _loadDrafts();
  }

  /// Riapre la bozza sopra la versione del server da cui era partita. Se nel
  /// frattempo quella è cambiata decide il tecnico: mai sovrascrivere.
  Future<void> _resumeDraft(SurveyDraft draft) async {
    if (_opening) return;
    setState(() => _opening = true);
    final survey = ref.read(surveyProvider);
    try {
      // Per una pratica nuova: magari la creazione era riuscita e la pagina
      // si è chiusa prima di saperlo.
      final isNew = draft.surveyId == null;
      SurveyRead? server;
      try {
        server = await ref
            .read(apiClientProvider)
            .getSurvey(draft.surveyId ?? draft.id);
      } on NotFoundException {
        server = null; // mai creata, oppure eliminata altrove
      } on ApiException catch (e) {
        // Senza rete una pratica nuova si riprende lo stesso: se era già sul
        // server lo si scopre al salvataggio.
        if (!isNew || e.statusCode != 0) rethrow;
      }
      if (!mounted) return;
      final untouched = server != null &&
          (isNew
              ? server.updatedAt == server.createdAt
              : server.version == draft.baseVersion);
      if (server == null) {
        isNew ? survey.loadDraft(draft) : await _resumeAsCopy(draft, null);
      } else if (SurveyNotifier.draftIsStored(draft, server)) {
        await _removeDraft(draft);
        survey.loadFrom(server);
      } else if (untouched) {
        survey.loadDraft(draft, server: server);
      } else {
        final choice = await askConflictChoice(context);
        if (choice == null) return;
        if (choice == ConflictChoice.copy) {
          await _resumeAsCopy(draft, server);
        } else {
          await _removeDraft(draft);
          survey.loadFrom(server);
        }
      }
      if (!mounted) return;
      if (draft.photosMissing) {
        _snack('Le ultime foto non erano state salvate: scattale di nuovo.',
            error: true);
      }
      setState(() => _opening = false);
      await _openWizard();
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      _snack(
          e.statusCode == 0
              ? 'Serve la connessione per riprendere questa pratica. La bozza resta qui.'
              : 'Impossibile riprendere la bozza: ${e.message}',
          error: true);
    } finally {
      if (mounted && _opening) setState(() => _opening = false);
    }
  }

  /// La copia ha una sua bozza: la vecchia si toglie solo quando c'è la nuova.
  Future<void> _resumeAsCopy(SurveyDraft draft, SurveyRead? server) async {
    final survey = ref.read(surveyProvider)
      ..loadDraft(draft, server: server, asCopy: true);
    final user = ref.read(authProvider).user;
    if (user == null) return;
    if (await ref.read(draftStoreProvider).write(user.id, survey.toDraft())) {
      await _removeDraft(draft);
    }
  }

  Future<void> _discardDraft(SurveyDraft draft) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Eliminare la bozza?'),
        content: Text('Le modifiche non salvate di "${draft.label}" '
            'andranno perse.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Elimina'),
          ),
        ],
      ),
    );
    if (ok == true) await _removeDraft(draft);
  }

  /// "Esci" cancella le bozze dal dispositivo: se ce ne sono, prima avvisa.
  Future<void> _logout() async {
    await _loadDrafts();
    if (!mounted) return;
    if (_drafts.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const ValueKey('logout_drafts'),
          backgroundColor: AppColors.surface,
          title: const Text('Hai modifiche non salvate'),
          content: const Text(
              'Uscendo vengono cancellate da questo dispositivo. Per non '
              'perderle annulla e tocca "Riprendi".'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Annulla'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.error),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Esci e cancella'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await ref.read(authProvider).logout();
  }

  Future<void> _newSurvey() async {
    ref.read(surveyProvider).startNew();
    await _openWizard();
  }

  Future<void> _openSurvey(SurveySummary row) async {
    if (_opening) return;
    // Una bozza di questa pratica ha modifiche che il server non ha.
    for (final draft in _drafts) {
      if ((draft.surveyId ?? draft.id) == row.id) return _resumeDraft(draft);
    }
    setState(() => _opening = true);
    try {
      final full = await ref.read(apiClientProvider).getSurvey(row.id);
      ref.read(surveyProvider).loadFrom(full);
      if (!mounted) return;
      setState(() => _opening = false);
      await _openWizard();
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      _snack('Impossibile aprire il sopralluogo: ${e.message}', error: true);
    } finally {
      if (mounted && _opening) setState(() => _opening = false);
    }
  }

  Future<void> _deleteSurvey(SurveySummary row) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Eliminare il sopralluogo?'),
        content: Text(
          '"${_titleOf(row)}" e tutte le sue foto verranno eliminati '
          'definitivamente.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Elimina'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(apiClientProvider).deleteSurvey(row.id);
      for (final draft in _drafts) {
        if ((draft.surveyId ?? draft.id) == row.id) await _removeDraft(draft);
      }
      _snack('Sopralluogo eliminato');
      _refresh();
    } on UnauthorizedException {
      await ref.read(authProvider).handleUnauthorized();
    } on ApiException catch (e) {
      _snack('Eliminazione non riuscita: ${e.message}', error: true);
    }
  }

  void _snack(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? AppColors.error : AppColors.surfaceElevated,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authProvider).user;
    final rows = _filtered();

    return Scaffold(
      appBar: AppBar(
        title: const Text('I miei sopralluoghi'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Account',
            icon: const Icon(Icons.account_circle_outlined),
            color: AppColors.surface,
            onSelected: (v) {
              if (v == 'logout') _logout();
              if (v == 'admin') _openAdmin();
              if (v == 'legal') showLegalDocumentsSheet(context);
            },
            itemBuilder: (_) => [
              PopupMenuItem<String>(
                enabled: false,
                child: Text(
                  user == null ? '' : '${user.name}\n${user.email}',
                  style: AppTextStyles.bodySmall,
                ),
              ),
              const PopupMenuDivider(),
              if (user?.isAdmin ?? false)
                const PopupMenuItem<String>(
                  key: ValueKey('menu_admin'),
                  value: 'admin',
                  child: Row(children: [
                    Icon(Icons.admin_panel_settings_outlined, size: 18),
                    SizedBox(width: 8),
                    Flexible(child: Text('Amministrazione')),
                  ]),
                ),
              const PopupMenuItem<String>(
                value: 'legal',
                child: Row(children: [
                  Icon(Icons.policy_outlined, size: 18),
                  SizedBox(width: 8),
                  Flexible(child: Text('Privacy e termini')),
                ]),
              ),
              const PopupMenuItem<String>(
                value: 'logout',
                child: Row(children: [
                  Icon(Icons.logout, size: 18),
                  SizedBox(width: 8),
                  Flexible(child: Text('Esci')),
                ]),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('new_survey'),
        onPressed: _newSurvey,
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('Nuovo sopralluogo'),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (_drafts.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final draft in _drafts)
                        _DraftBanner(
                          key: ValueKey('draft_${draft.id}'),
                          draft: draft,
                          onResume: () => _resumeDraft(draft),
                          onDiscard: () => _discardDraft(draft),
                        ),
                    ],
                  ),
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refresh,
                  color: AppColors.primary,
                  child: _buildBody(rows),
                ),
              ),
            ],
          ),
          if (_opening)
            const ColoredBox(
              color: Color(0x88000000),
              child: Center(
                child: CircularProgressIndicator(color: AppColors.primary),
              ),
            ),
        ],
      ),
    );
  }

  List<SurveySummary> _filtered() {
    final all = _surveys ?? const <SurveySummary>[];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where((s) => [s.title, s.clientName, s.address]
            .whereType<String>()
            .any((v) => v.toLowerCase().contains(q)))
        .toList(growable: false);
  }

  Widget _buildBody(List<SurveySummary> rows) {
    if (_surveys == null && _loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }
    if (_error != null && _surveys == null) {
      return _Message(
        icon: Icons.cloud_off,
        title: _error!,
        action: OutlinedButton(onPressed: _refresh, child: const Text('Riprova')),
      );
    }
    if ((_surveys ?? const []).isEmpty) {
      return const _Message(
        icon: Icons.home_work_outlined,
        title: 'Nessun sopralluogo ancora',
        subtitle:
            'Tocca "Nuovo sopralluogo" per raccogliere dati e foto del primo edificio.',
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.md, AppSpacing.sm, AppSpacing.md, 96),
      children: [
        TextField(
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(
            hintText: 'Cerca per cliente, pratica o indirizzo',
            prefixIcon: const Icon(Icons.search),
            filled: true,
            fillColor: AppColors.surfaceElevated,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.xl),
            child: Text('Nessun risultato per "$_query"',
                textAlign: TextAlign.center, style: AppTextStyles.bodyMedium),
          ),
        for (final row in rows)
          _SurveyCard(
            key: ValueKey('survey_${row.id}'),
            row: row,
            title: _titleOf(row),
            onTap: () => _openSurvey(row),
            onDelete: () => _deleteSurvey(row),
          ),
      ],
    );
  }
}

String _titleOf(SurveySummary s) {
  for (final v in [s.title, s.clientName, s.address]) {
    if (v != null && v.trim().isNotEmpty) return v.trim();
  }
  return 'Sopralluogo senza titolo';
}

String _formatDate(DateTime d) {
  final l = d.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(l.day)}/${two(l.month)}/${l.year} ${two(l.hour)}:${two(l.minute)}';
}

class _DraftBanner extends StatelessWidget {
  const _DraftBanner({
    super.key,
    required this.draft,
    required this.onResume,
    required this.onDiscard,
  });

  final SurveyDraft draft;
  final VoidCallback onResume;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(
          AppSpacing.md, AppSpacing.sm, AppSpacing.md, 0),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Modifiche non salvate: ${draft.label}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.titleMedium),
          Text('Rimaste su questo dispositivo, ${_formatDate(draft.savedAt)}',
              style: AppTextStyles.bodySmall),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            children: [
              FilledButton(
                key: ValueKey('draft_resume_${draft.id}'),
                onPressed: onResume,
                child: const Text('Riprendi'),
              ),
              TextButton(
                onPressed: onDiscard,
                child: const Text('Elimina'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SurveyCard extends StatelessWidget {
  const _SurveyCard({
    super.key,
    required this.row,
    required this.title,
    required this.onTap,
    required this.onDelete,
  });

  final SurveySummary row;
  final String title;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final subtitle = [
      if (row.clientName != null &&
          row.clientName!.isNotEmpty &&
          row.clientName != title)
        row.clientName!,
      if (row.comune != null && row.comune!.isNotEmpty && row.comune != title)
        row.comune!
      else if (row.address != null && row.address!.isNotEmpty && row.address != title)
        row.address!,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Material(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                _ClassBadge(letter: row.estimatedClass),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.titleLarge),
                      if (subtitle.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.bodySmall),
                      ],
                      const SizedBox(height: AppSpacing.xs),
                      Wrap(
                        spacing: AppSpacing.sm,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _StatusChip(completed: row.isCompleted),
                          Text(_formatDate(row.updatedAt),
                              style: AppTextStyles.bodySmall),
                          if (row.photoCount > 0)
                            Text('📷 ${row.photoCount}',
                                style: AppTextStyles.bodySmall),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Elimina',
                  icon: const Icon(Icons.delete_outline,
                      color: AppColors.textMuted),
                  onPressed: onDelete,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ClassBadge extends StatelessWidget {
  const _ClassBadge({required this.letter});

  final String? letter;

  @override
  Widget build(BuildContext context) {
    final color =
        letter == null ? AppColors.border : EnergyClass.of(letter!).color;
    return Tooltip(
      message: 'Classe stimata (DM 26/06/2015, stima preliminare: non è un APE)',
      child: Container(
        width: 48,
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: color),
        ),
        child: Text(
          letter ?? '–',
          style: TextStyle(
              color: color, fontWeight: FontWeight.w800, fontSize: 16),
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.completed});

  final bool completed;

  @override
  Widget build(BuildContext context) {
    final color = completed ? AppColors.success : AppColors.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(AppRadius.full),
      ),
      child: Text(
        completed ? 'Completato' : 'Bozza',
        style: TextStyle(
            color: color, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    // ListView so RefreshIndicator keeps working on empty/error states.
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xl),
      children: [
        const SizedBox(height: 80),
        Icon(icon, size: 64, color: AppColors.textMuted),
        const SizedBox(height: AppSpacing.md),
        Text(title,
            textAlign: TextAlign.center, style: AppTextStyles.headlineMedium),
        if (subtitle != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(subtitle!,
              textAlign: TextAlign.center, style: AppTextStyles.bodyMedium),
        ],
        if (action != null) ...[
          const SizedBox(height: AppSpacing.lg),
          Center(child: action),
        ],
      ],
    );
  }
}
