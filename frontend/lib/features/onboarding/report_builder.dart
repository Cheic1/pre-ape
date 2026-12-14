/// Builds a printable HTML report from the collected [SurveyData].
///
/// The HTML is self-contained (inline CSS, embedded photos) so the user can
/// open it offline, print it, or save it as PDF from the browser.
library;

import 'package:pre_ape/features/onboarding/energy_options.dart';
import 'package:pre_ape/features/onboarding/glossary.dart';
import 'package:pre_ape/features/onboarding/survey_provider.dart';
import 'package:pre_ape/features/onboarding/web_media.dart';
import 'package:pre_ape/models/account.dart';
import 'package:pre_ape/models/energy.dart';
import 'package:pre_ape/models/survey.dart';

String _esc(Object? value) {
  final s = value?.toString();
  if (s == null || s.isEmpty) return '—';
  return s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}

String _n(Object? v, [int decimals = 0]) {
  final d = (v as num?)?.toDouble();
  if (d == null) return '—';
  return d.toStringAsFixed(decimals).replaceAll('.', ',');
}

String _eur(num v) {
  final s = v.round().abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
    b.write(s[i]);
  }
  return '€ $b';
}

const _classColors = {
  'A4': '#00853F', 'A3': '#2E9E3E', 'A2': '#5DB33D', 'A1': '#8CC63F',
  'B': '#C9D92B', 'C': '#FFD21B', 'D': '#FBB01F', 'E': '#F47B20',
  'F': '#EE3B24', 'G': '#C81E1E',
};

String _row(String label, Object? value, {bool assumed = false}) =>
    '<tr><td>${_esc(label)}</td><td>${_esc(value)}${assumed ? ' <span class="est">stimato</span>' : ''}</td></tr>';

/// Intestazione con logo e dati dello studio (vuota se il profilo è vuoto).
String _studioHeader(StudioProfile? p) {
  if (p == null || p.isEmpty) return '';
  final logo = p.logo != null && isImageDataUrl(p.logo!)
      ? '<img class="logo" src="${_esc(p.logo)}" alt="Logo dello studio">'
      : '';
  final lines = [
    if (p.studioNome != null) '<b>${_esc(p.studioNome)}</b>',
    if (p.tecnico != null) _esc(p.tecnico),
    if (p.albo != null) _esc(p.albo),
    if (p.indirizzo != null) _esc(p.indirizzo),
    [
      if (p.telefono != null) 'Tel. ${_esc(p.telefono)}',
      if (p.email != null) _esc(p.email),
    ].join(' · '),
    if (p.piva != null) 'P.IVA ${_esc(p.piva)}',
  ].where((l) => l.isNotEmpty).join('<br>');
  return '<div class="studio">$logo<div>$lines</div></div>';
}

String _signature(StudioProfile? p) {
  final who = p?.tecnico ?? p?.studioNome;
  return '''
  <div class="sign">
    <div>Data ____________________</div>
    <div>Il tecnico${who == null ? '' : '<br>${_esc(who)}'}<br><br>____________________</div>
  </div>''';
}

/// [cened]: scheda CENED dei dati salvati (opzionale, sezione omessa se null).
/// [studio]: intestazione dello studio (logo, contatti) in testa al report.
/// [forClient]: versione da consegnare al cliente: niente scheda CENED, note
/// interne e dettagli di calcolo, con spazio per la firma del tecnico.
String buildReportHtml(SurveyData s,
    {CenedSheet? cened, StudioProfile? studio, bool forClient = false}) {
  final now = DateTime.now();
  final date =
      '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
  final r = s.result;
  final b = s.building;
  final assumed = {for (final a in r?.assunzioni ?? const <Assumption>[]) a.campo};

  String opt(String key, String label) =>
      _row(label, optionLabel(key, b[key]), assumed: assumed.contains(key));
  String numRow(String key, String label, String unit) => _row(
      label, b[key] == null ? null : '${_n(b[key], b[key] is int ? 0 : 1)} $unit',
      assumed: assumed.contains(key));

  // Solo data-URL immagine validati diventano `src` (mai prefissi esterni o
  // `data:text/html`): le foto non valide vengono semplicemente ignorate.
  final photoSections = s.photos.entries
      .where((e) => isImageDataUrl(e.value))
      .map((e) => '''
      <figure>
        <img src="${_esc(e.value)}" alt="${_esc(e.key)}">
        <figcaption>${_esc(e.key)}</figcaption>
      </figure>''')
      .join('\n');

  final additionalValid =
      s.additionalPhotos.where(isImageDataUrl).toList(growable: false);
  final additionalSections = [
    for (var i = 0; i < additionalValid.length; i++)
      '''
      <figure>
        <img src="${_esc(additionalValid[i])}" alt="Foto aggiuntiva ${i + 1}">
        <figcaption>Foto aggiuntiva ${i + 1}</figcaption>
      </figure>''',
  ].join('\n');

  final isFlat = b['tipologia'] == null || b['tipologia'] == 'appartamento';
  // Appartamento: copertura solo all'ultimo piano, pavimento solo al piano
  // terra (come nel calcolo); negli altri casi le righe sarebbero fuorvianti.
  final piano = b['piano'];
  final hasRoof = !isFlat || piano == null || piano == 'ultimo' || piano == 'unico';
  final hasFloor = !isFlat || piano == null || piano == 'terra' || piano == 'unico';
  final pv = (b['fotovoltaico_kwp'] as num?) ?? 0;

  return '''<!DOCTYPE html>
<html lang="it">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1.0">
<title>Pre-APE – ${_esc(s.title ?? s.address)}</title>
<style>
  * { box-sizing: border-box; }
  body { font-family: 'Inter', system-ui, sans-serif; color: #1a1a1a;
         margin: 0; padding: 32px; background: #f6f7f9; }
  .card { background: #fff; max-width: 860px; margin: 0 auto;
          border: 1px solid #e2e5ea; border-radius: 12px; padding: 32px; }
  h1 { margin: 0 0 4px; font-size: 24px; }
  .sub { color: #667085; font-size: 14px; margin-bottom: 24px; }
  h2 { font-size: 16px; margin: 28px 0 12px; color: #344054;
       border-bottom: 1px solid #e2e5ea; padding-bottom: 6px; }
  table { width: 100%; border-collapse: collapse; font-size: 14px; }
  td, th { padding: 7px 4px; border-bottom: 1px solid #f0f2f5; }
  th { text-align: left; color: #667085; font-weight: 500; font-size: 12px; }
  td:first-child { color: #667085; }
  .kv td:first-child { width: 45%; }
  .kv td:last-child { font-weight: 600; text-align: right; }
  .num { text-align: right; }
  .grid { display: flex; gap: 24px; flex-wrap: wrap; }
  .grid > div { flex: 1 1 320px; }
  .scale div { color: #fff; font-weight: 700; font-size: 12px; margin: 2px 0;
               padding: 3px 8px; border-radius: 0 10px 10px 0; opacity: .45; }
  .scale div.on { opacity: 1; font-size: 15px; padding: 6px 8px; }
  .big { font-size: 56px; font-weight: 800; line-height: 1; }
  .est { font-size: 10px; font-weight: 600; color: #b54708; background: #fef0c7;
         border-radius: 8px; padding: 1px 6px; }
  .badge { display: inline-block; color: #fff; font-weight: 700;
           border-radius: 6px; padding: 2px 8px; }
  .kpis { display: flex; gap: 12px; flex-wrap: wrap; margin: 16px 0 0; }
  .kpi { flex: 1 1 150px; border: 1px solid #e2e5ea; border-radius: 10px; padding: 10px 12px; }
  .kpi b { display: block; font-size: 18px; }
  .kpi span { color: #667085; font-size: 12px; }
  .photos { display: flex; flex-wrap: wrap; gap: 12px; }
  .note { font-size: 12px; color: #667085; margin: 8px 0 0; }
  .notes { white-space: pre-wrap; font-size: 14px; }
  figure { margin: 0; width: 160px; }
  figure img { width: 160px; height: 120px; object-fit: cover;
               border-radius: 8px; border: 1px solid #e2e5ea; }
  figcaption { font-size: 12px; color: #667085; text-align: center; }
  h3 { font-size: 14px; margin: 18px 0 6px; color: #475467; }
  .missing td { background: #fffaeb; }
  .missing td:last-child { color: #b54708; font-style: italic; }
  .field { display: block; font-size: 10px; color: #98a2b3;
           font-family: ui-monospace, monospace; }
  .studio { display: flex; gap: 16px; align-items: center; font-size: 13px;
            color: #344054; border-bottom: 2px solid #e2e5ea; padding-bottom: 16px;
            margin-bottom: 20px; line-height: 1.45; }
  .studio .logo { max-width: 140px; max-height: 80px; object-fit: contain; }
  .sign { display: flex; justify-content: space-between; gap: 24px; margin-top: 36px;
          font-size: 13px; color: #344054; }
  .footer { margin-top: 28px; font-size: 12px; color: #98a2b3;
            border-top: 1px solid #e2e5ea; padding-top: 12px; }
  @media print { body { background: #fff; padding: 0; }
                 .card { border: none; } h2 { break-after: avoid; } }
</style>
</head>
<body>
<div class="card">
  ${_studioHeader(studio)}
  <h1>${forClient ? 'Valutazione energetica preliminare' : 'Pre-APE – Valutazione energetica preliminare'}</h1>
  <div class="sub">Sopralluogo del $date${s.title != null && s.title!.isNotEmpty ? ' · ${_esc(s.title)}' : ''}</div>

  ${r == null ? '<p>Stima non disponibile.</p>' : forClient ? _clientSummary(r) : _summary(r)}

  <h2>Pratica</h2>
  <table class="kv">
    ${_row('Riferimento', s.title)}
    ${_row('Cliente', s.clientName)}
    ${_row('Indirizzo', s.address)}
    ${s.hasLocation ? _row('Coordinate', '${s.latitude.toStringAsFixed(5)}, ${s.longitude.toStringAsFixed(5)}') : ''}
    ${_row('Comune', r?.comune?.label, assumed: assumed.contains('comune'))}
    ${_row('Zona climatica / gradi giorno', r == null ? null : '${r.zona} / ${r.gradiGiorno} GG')}
  </table>

  ${_cadastral(s.cadastral)}

  <h2>Edificio</h2>
  <table class="kv">
    ${opt('tipologia', 'Tipologia')}
    ${numRow('anno_costruzione', 'Anno di costruzione', '')}
    ${isFlat ? opt('piano', 'Posizione') : opt('numero_piani', 'Piani riscaldati')}
    ${_row('Superficie utile', '${_n(s.squareMeters)} m²')}
    ${_row('Altezza netta', '${_n(s.avgHeight, 2)} m')}
    ${_row('Volume netto', '${_n(s.squareMeters * s.avgHeight)} m³')}
    ${opt('lati_esposti', 'Lati esposti')}
    ${opt('orientamento', 'Orientamento finestre')}
  </table>

  <h2>Involucro</h2>
  <table class="kv">
    ${opt('muratura', 'Muratura')}
    ${opt('spessore_muri', 'Spessore muri')}
    ${opt('isolamento_pareti_cm', 'Isolamento pareti')}
    ${b['copertura'] != null && hasRoof ? opt('copertura', 'Copertura') : ''}
    ${b['isolamento_copertura_cm'] != null && hasRoof ? opt('isolamento_copertura_cm', 'Isolamento copertura') : ''}
    ${b['pavimento'] != null && hasFloor ? opt('pavimento', 'Pavimento verso') : ''}
    ${b['isolamento_pavimento_cm'] != null && hasFloor ? opt('isolamento_pavimento_cm', 'Isolamento pavimento') : ''}
    ${opt('telaio', 'Telaio')}
    ${opt('vetro', 'Vetro')}
    ${numRow('superficie_finestrata', 'Superficie finestrata', 'm²')}
  </table>
  ${r == null || forClient ? '' : _envelope(r)}

  <h2>Impianti</h2>
  <table class="kv">
    ${opt('generatore', 'Generatore')}
    ${usesFuel(b['generatore']) ? opt('combustibile', 'Combustibile') : ''}
    ${numRow('anno_generatore', 'Anno generatore', '')}
    ${numRow('potenza_kw', 'Potenza', 'kW')}
    ${opt('impianto', 'Impianto')}
    ${opt('terminali', 'Terminali')}
    ${opt('regolazione', 'Regolazione')}
    ${opt('acs', 'Acqua calda sanitaria')}
    ${_row('Solare termico', b['solare_termico'] == true ? 'Sì' : 'No')}
    ${opt('raffrescamento', 'Raffrescamento')}
    ${opt('vmc', 'Ventilazione')}
    ${_row('Fotovoltaico', pv <= 0 ? 'No' : '${_n(pv, 1)} kWp')}
    ${r == null || forClient ? '' : _row('Rendimento globale riscaldamento', _n(r.impianto['eta_h_globale'], 2))}
  </table>

  ${r == null ? '' : _consumption(r)}
  ${r == null ? '' : _improvements(r, forClient: forClient, condominio: b['tipologia'] == null || b['tipologia'] == 'appartamento' || b['impianto'] == 'centralizzato')}
  ${r == null || r.assunzioni.isEmpty ? '' : forClient ? _assumedNote : _assumptions(r)}
  ${forClient ? '' : _glossaryHtml()}
  ${cened == null || forClient ? '' : _cened(cened)}

  <h2>Rilievo fotografico</h2>
  ${photoSections.isEmpty ? '<p>Nessuna foto inserita.</p>' : '<div class="photos">\n$photoSections\n</div>'}

  <h2>Foto aggiuntive</h2>
  ${additionalValid.isEmpty ? '<p>Nessuna foto aggiuntiva.</p>' : '<div class="photos">\n$additionalSections\n</div>'}

  ${forClient ? _signature(studio) : _notes(s.notes)}

  <div class="footer">
    ${_esc(r?.metodo ?? '')}<br>
    ${forClient && studio?.studioNome != null ? 'Documento predisposto da ${_esc(studio!.studioNome)} con Pre-APE' : 'Documento generato da Pre-APE'} – stima preliminare ai fini del sopralluogo.
    Non sostituisce l'attestato di prestazione energetica (APE) ai sensi del
    D.Lgs. 192/2005 e del DM 26/06/2015, che va redatto da un soggetto
    certificatore abilitato con software conforme alle UNI/TS 11300.
  </div>
</div>
</body>
</html>''';
}

String _summary(EnergyResult r) {
  final color = _classColors[r.classe] ?? '#667085';
  final scale = [
    for (final c in _classColors.entries)
      '<div class="${c.key == r.classe ? 'on' : ''}" style="background:${c.value};'
          'width:${35 + 6.5 * _classColors.keys.toList().indexOf(c.key)}%">${c.key}</div>',
  ].join();
  return '''
  <div class="grid">
    <div>
      <div style="color:#667085;font-size:13px">Classe energetica stimata</div>
      <div class="big" style="color:$color">${_esc(r.classe)}</div>
      <table class="kv" style="margin-top:12px">
        ${_row('EPgl,nren', '${_n(r.epGlNren, 1)} kWh/m²anno')}
        ${_row('EPgl,ren', '${_n(r.epGlRen, 1)} kWh/m²anno')}
        ${_row('EPgl,nren,rif,standard (2019/21)', '${_n(r.epRifStandard, 1)} kWh/m²anno')}
        ${_row('Rapporto (scala DM 26/06/2015)', _n(r.rapportoEp, 2))}
        ${_row('Qualità involucro invernale', r.qualitaInvernale)}
      </table>
    </div>
    <div class="scale">$scale</div>
  </div>
  <div class="kpis">
    <div class="kpi"><b>${_eur(r.costoAnnuoEur)}</b><span>spesa energetica annua</span></div>
    <div class="kpi"><b>${_n(r.co2KgAnno / 1000, 1)} t</b><span>CO₂ all'anno (${_n(r.co2KgM2, 1)} kg/m²)</span></div>
    <div class="kpi"><b>${_n(r.epValue('h_nd'), 1)}</b><span>EPH,nd kWh/m²anno</span></div>
  </div>
  <h2>Energia primaria non rinnovabile per servizio</h2>
  <table>
    <tr><th>Servizio</th><th class="num">kWh/m²anno</th></tr>
    <tr><td>Riscaldamento</td><td class="num">${_n(r.epValue('h_nren'), 1)}</td></tr>
    <tr><td>Acqua calda sanitaria</td><td class="num">${_n(r.epValue('w_nren'), 1)}</td></tr>
    <tr><td>Raffrescamento</td><td class="num">${_n(r.epValue('c_nren'), 1)}</td></tr>
    <tr><td>Ventilazione meccanica</td><td class="num">${_n(r.epValue('v_nren'), 1)}</td></tr>
    <tr><td>Fotovoltaico (autoconsumo)</td><td class="num">${_n(r.epValue('fv_nren'), 1)}</td></tr>
    <tr><td><b>Totale EPgl,nren</b></td><td class="num"><b>${_n(r.epGlNren, 1)}</b></td></tr>
  </table>''';
}

String _envelope(EnergyResult r) {
  final geo = r.geometria;
  final u = r.trasmittanze;
  final lim = r.trasmittanzeLimite;
  final rows = [
    ('Pareti opache', 'pareti', 'pareti_opache'),
    ('Copertura', 'copertura', 'copertura'),
    ('Pavimento', 'pavimento', 'pavimento'),
    ('Serramenti', 'finestre', 'superfici_finestrate'),
  ].where((e) => ((geo[e.$3] as num?) ?? 0) > 0);
  return '''
  <table style="margin-top:12px">
    <tr><th>Elemento</th><th class="num">Superficie m²</th><th class="num">U stimata W/m²K</th><th class="num">U riferimento</th></tr>
    ${rows.map((e) => '<tr><td>${e.$1}</td><td class="num">${_n(geo[e.$3])}</td><td class="num">${_n(u[e.$2], 2)}</td><td class="num">${_n(lim[e.$2], 2)}</td></tr>').join('\n    ')}
  </table>
  <p class="note">Trasmittanze da abaco per epoca e tipologia (UNI/TS 11300-1), riferimento DM 26/06/2015 App. A (2019/21).</p>''';
}

String _consumption(EnergyResult r) => '''
  <h2>Consumi e costi annui stimati</h2>
  <table>
    <tr><th>Vettore</th><th class="num">Quantità</th><th class="num">kWh</th><th class="num">Costo</th></tr>
    ${r.consumi.map((c) => '<tr><td>${_esc(c.label)}</td><td class="num">${_n(c.quantita)} ${_esc(c.unita)}</td><td class="num">${_n(c.kwh)}</td><td class="num">${_eur(c.costoEur)}</td></tr>').join('\n    ')}
    <tr><td><b>Totale</b></td><td></td><td></td><td class="num"><b>${_eur(r.costoAnnuoEur)}</b></td></tr>
  </table>
  <p class="note">Uso convenzionale (20 °C, periodo di riscaldamento di legge) e prezzi medi indicativi: i consumi reali dipendono dalle abitudini.</p>''';

String _improvements(EnergyResult r, {bool forClient = false, bool condominio = true}) {
  if (r.interventi.isEmpty) return '';
  if (forClient) return _clientImprovements(r, condominio: condominio);
  return '''
  <h2>Interventi migliorativi raccomandati</h2>
  <table>
    <tr><th>Intervento</th><th class="num">Classe dopo</th><th class="num">Riduzione consumi</th><th class="num">Risparmio/anno</th><th class="num">Costo indicativo</th><th class="num">Incentivo</th><th class="num">Rientro</th><th class="num">Rientro con incentivo</th></tr>
    ${r.interventi.map((i) => '<tr${i.isGlobal ? ' style="font-weight:700"' : ''}><td>${_esc(i.intervento)}</td><td class="num"><span class="badge" style="background:${_classColors[i.classe] ?? '#667085'}">${_esc(i.classe)}</span></td><td class="num">${_n(i.riduzioneEpPct)}%</td><td class="num">${_eur(i.risparmioAnnuoEur)}</td><td class="num">${_eur(i.investimentoEur)}</td><td class="num">${_clientIncentive(i)}</td><td class="num">${i.tempoRitornoAnni == null ? '—' : '${_n(i.tempoRitornoAnni)} anni'}</td><td class="num">${i.tempoRitornoNettoAnni == null ? (i.hasIncentive ? '&gt; 15 anni' : '—') : '${_n(i.tempoRitornoNettoAnni, 1)} anni'}</td></tr>').join('\n    ')}
  </table>
  <p class="note">Costi parametrici indicativi (IVA inclusa), da verificare con preventivi. «Rientro» è al lordo degli incentivi; «Rientro con incentivo» somma al risparmio le rate annuali dell'incentivo (detrazione in 10 anni o Conto Termico).${r.noteIncentivi == null ? '' : ' ${_esc(r.noteIncentivi!)}'}</p>''';
}

String _money(num v) => '€ ${v.toStringAsFixed(2).replaceAll('.', ',')}';

String _cadastral(List<CadastralUnit> units) {
  final filled = units.where((u) => !u.isEmpty).toList(growable: false);
  if (filled.isEmpty) {
    return '<h2>Dati catastali</h2>\n  <p>Nessun dato catastale inserito.</p>';
  }
  String join(List<String?> parts, String sep) =>
      parts.whereType<String>().join(sep);
  final rows = filled.map((u) => '<tr>'
      '<td>${_esc(u.sezioneUrbana)}</td>'
      '<td>${_esc(u.foglio)}</td>'
      '<td>${_esc(u.particella)}</td>'
      '<td>${_esc(u.subalterno)}</td>'
      '<td>${_esc(u.categoria)}</td>'
      '<td>${_esc(u.classe)}</td>'
      '<td>${_esc(u.consistenza)}</td>'
      '<td class="num">${u.superficieMq == null ? '—' : '${_n(u.superficieMq)} m²'}</td>'
      '<td class="num">${u.renditaEuro == null ? '—' : _money(u.renditaEuro!)}</td>'
      '<td>${_esc(join([u.comune, if (u.codiceComune != null) '(${u.codiceComune})', u.provincia], ' '))}</td>'
      '<td>${_esc(join([u.indirizzo, if (u.piano != null) 'piano ${u.piano}'], ', '))}</td>'
      '</tr>');
  return '''
  <h2>Dati catastali</h2>
  <table>
    <tr><th>Sez.</th><th>Foglio</th><th>Part.</th><th>Sub.</th><th>Cat.</th><th>Cl.</th><th>Consistenza</th><th class="num">Superficie</th><th class="num">Rendita</th><th>Comune</th><th>Indirizzo</th></tr>
    ${rows.join('\n    ')}
  </table>''';
}

String _cened(CenedSheet sheet) {
  final sections = sheet.sections.map((sec) {
    final rows = sec.rows.map((row) {
      final value = row.missing ? 'da rilevare' : row.displayValue;
      final field = row.cenedField == null
          ? ''
          : '<span class="field">${_esc(row.cenedField)}</span>';
      final est = row.estimated && !row.missing
          ? ' <span class="est">stimato</span>'
          : '';
      return '<tr${row.missing ? ' class="missing"' : ''}>'
          '<td>${_esc(row.label)}$field</td><td>${_esc(value)}$est</td></tr>';
    }).join('\n    ');
    return '''
  <h3>${_esc(sec.title)}</h3>
  <table class="kv">
    ${rows.isEmpty ? '<tr><td colspan="2">Nessun dato.</td></tr>' : rows}
  </table>''';
  }).join('\n');
  return '''
  <h2>Scheda CENED</h2>
  <p class="note">${_esc(sheet.disclaimer)}</p>
  <p class="note">Dati ordinati come le schermate di CENED+2.0, da ricopiare nel software. Righe evidenziate: dato da rilevare.</p>
$sections''';
}

String _assumptions(EnergyResult r) => '''
  <h2>Dati non rilevati (valori tipici usati)</h2>
  <table class="kv">
    ${r.assunzioni.map((a) => _row(a.descrizione, a.valore)).join('\n    ')}
  </table>''';

const _assumedNote = '<p class="note">Alcuni dati non rilevati durante il '
    'sopralluogo sono stati stimati con valori tipici per l\'epoca e la '
    'tipologia dell\'edificio.</p>';

String _notes(String? notes) => '''
  <h2>Note del tecnico</h2>
  <p class="notes">${_esc(notes)}</p>''';

/// Riepilogo per il cliente: classe, spesa e CO₂ in parole semplici, senza
/// le sigle tecniche (EPgl,nren, rapporto con l'edificio di riferimento…).
String _clientSummary(EnergyResult r) {
  final color = _classColors[r.classe] ?? '#667085';
  final scale = [
    for (final c in _classColors.entries)
      '<div class="${c.key == r.classe ? 'on' : ''}" style="background:${c.value};'
          'width:${35 + 6.5 * _classColors.keys.toList().indexOf(c.key)}%">${c.key}</div>',
  ].join();
  return '''
  <div class="grid">
    <div>
      <div style="color:#667085;font-size:13px">Classe energetica stimata</div>
      <div class="big" style="color:$color">${_esc(r.classe)}</div>
      <p class="note">Su una scala da A4 (la migliore) a G (la peggiore). È una
      stima preliminare fatta durante il sopralluogo: la classe ufficiale è
      quella dell'attestato (APE).</p>
    </div>
    <div class="scale">$scale</div>
  </div>
  <div class="kpis">
    <div class="kpi"><b>${_eur(r.costoAnnuoEur)}</b><span>spesa stimata all'anno per riscaldamento, acqua calda e impianti</span></div>
    <div class="kpi"><b>${_n(r.co2KgAnno / 1000, 1)} t</b><span>di CO₂ emesse all'anno</span></div>
  </div>''';
}

String _clientPayback(Improvement i) {
  final saving = i.risparmioAnnuoEur;
  double? years = i.hasIncentive ? i.tempoRitornoNettoAnni : i.tempoRitornoAnni;
  if (years == null && saving > 50) {
    // il motore calcola il rientro netto solo entro 15 anni: oltre lo stimiamo qui
    final cost = i.investimentoEur - (i.hasIncentive ? i.incentivoEur : 0);
    years = cost <= 0 ? 0.0 : cost / saving;
  }
  if (years == null) return 'non si ripaga col solo risparmio';
  if (years > 25) return 'oltre 25 anni: conviene solo insieme ad altri lavori';
  if (years > 15) return 'circa ${_n(years)} anni (lungo)';
  return 'circa ${_n(years)} anni';
}

String _clientIncentive(Improvement i) {
  if (!i.hasIncentive) return '—';
  final tipo = i.incentivoTipo;
  return tipo == null ? _eur(i.incentivoEur) : '${_eur(i.incentivoEur)}<br><span class="note">${_esc(tipo)}</span>';
}

String _clientImprovements(EnergyResult r, {bool condominio = true}) => '''
  <h2>Interventi che migliorerebbero la casa</h2>
  <table>
    <tr><th>Intervento</th><th class="num">Classe dopo l'intervento</th><th class="num">Risparmio all'anno</th><th class="num">Costo indicativo</th><th class="num">Incentivo</th><th class="num">Si ripaga in</th></tr>
    ${r.interventi.map((i) => '<tr${i.isGlobal ? ' style="font-weight:700"' : ''}><td>${_esc(i.intervento)}</td><td class="num"><span class="badge" style="background:${_classColors[i.classe] ?? '#667085'}">${_esc(i.classe)}</span></td><td class="num">${_eur(i.risparmioAnnuoEur)}</td><td class="num">${_eur(i.investimentoEur)}</td><td class="num">${_clientIncentive(i)}</td><td class="num">${_clientPayback(i)}</td></tr>').join('\n    ')}
  </table>
  <p class="note">Costi indicativi IVA inclusa, da confermare con preventivi. «Si ripaga
  in» tiene conto del risparmio in bolletta e, dove c'è, dell'incentivo (detrazione
  fiscale in 10 rate oppure Conto Termico).${condominio ? ' Gli interventi sulle parti comuni (cappotto, facciata, copertura di un condominio) richiedono la delibera dell\'assemblea.' : ''}
  L'incentivo dipende dalla situazione fiscale di chi paga e dalle regole in vigore.</p>''';

String _glossaryHtml() => '''
  <h2>Legenda delle sigle</h2>
  <table class="kv">
    ${glossary.map((g) => '<tr><td>${_esc(g.$1)}</td><td style="text-align:left;font-weight:400">${_esc(g.$2)}</td></tr>').join('\n    ')}
  </table>''';
