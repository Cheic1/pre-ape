// Pagina /demo: giro guidato e prova degli interventi. I dati arrivano da demo-data.js.
(function () {
  'use strict';
  const $ = (id) => document.getElementById(id);

  // --- Giro guidato ---
  const passi = [...document.querySelectorAll('[data-passo]')];
  const pannelli = [...document.querySelectorAll('[data-pannello]')];
  let passo = 0;
  function mostraPasso(n) {
    passo = Math.max(0, Math.min(passi.length - 1, n));
    passi.forEach((b, i) => b.setAttribute('aria-pressed', String(i === passo)));
    pannelli.forEach((p, i) => { p.hidden = i !== passo; });
    $('indietro').disabled = passo === 0;
    $('avanti').disabled = passo === passi.length - 1;
  }
  passi.forEach((b, i) => b.addEventListener('click', () => mostraPasso(i)));
  $('indietro').addEventListener('click', () => mostraPasso(passo - 1));
  $('avanti').addEventListener('click', () => mostraPasso(passo + 1));

  // --- Prova gli interventi ---
  const CLASSI = {
    A4: '#0a7a45', A3: '#2f8a3c', A2: '#4c8f35', A1: '#66902f', B: '#8a8a25',
    C: '#a58a1c', D: '#b3761a', E: '#d9691a', F: '#e03e24', G: '#a81f24',
  };
  const numero = (v, d = 0) => v.toLocaleString('it-IT', { useGrouping: 'always', minimumFractionDigits: d, maximumFractionDigits: d });
  const euro = (v) => numero(v) + ' €';
  let casa = window.PREAPE_DEMO[0];
  let scelto = null;

  function bottone(testo, attivo, azione) {
    const b = document.createElement('button');
    b.type = 'button';
    b.className = 'chip';
    b.textContent = testo;
    b.setAttribute('aria-pressed', String(attivo));
    b.addEventListener('click', azione);
    return b;
  }
  function voce(etichetta, valore) {
    const div = document.createElement('div');
    const dt = document.createElement('dt');
    const dd = document.createElement('dd');
    dt.textContent = etichetta;
    dd.textContent = valore;
    div.append(dt, dd);
    return div;
  }
  function segna(contenitore, indice) {
    [...contenitore.children].forEach((b, i) => b.setAttribute('aria-pressed', String(i === indice)));
  }
  function mostraEsito() {
    const classe = scelto ? scelto.classe : casa.classe;
    $('esito-titolo').textContent = !scelto ? 'Oggi: classe ' + classe
      : classe === casa.classe ? 'Resta in classe ' + classe
        : 'Da classe ' + casa.classe + ' a classe ' + classe;
    $('scala').replaceChildren(...Object.keys(CLASSI).map((nome, i) => {
      const s = document.createElement('span');
      s.textContent = nome;
      s.style.width = (40 + i * 6) + '%';
      s.style.background = CLASSI[nome];
      if (nome === classe) s.className = 'attiva';
      else if (nome === casa.classe) {
        s.className = 'prima';
        s.append(Object.assign(document.createElement('em'), { textContent: 'oggi' }));
      }
      return s;
    }));
    $('numeri').replaceChildren(...(scelto ? [
      voce('Energia (EPgl,nren)', numero(scelto.ep, 1) + ' kWh/m² anno'),
      voce('Risparmio', euro(scelto.risparmio) + '/anno'),
      voce('Costo indicativo', euro(scelto.costo)),
      voce('Incentivo stimato', scelto.incentivo ? euro(scelto.incentivo) : 'nessuno'),
      voce(scelto.incentivo ? 'Rientro con incentivo' : 'Rientro',
        scelto.rientro === null ? 'oltre 15 anni' : 'circa ' + numero(scelto.rientro) + ' anni'),
    ] : [
      voce('Energia (EPgl,nren)', numero(casa.ep, 1) + ' kWh/m² anno'),
      voce('Spesa stimata', euro(casa.spesa) + '/anno'),
      voce('Emissioni CO₂', numero(casa.co2 / 1000, 1) + ' t/anno'),
    ]));
  }
  function mostraCasa() {
    scelto = null;
    $('casa-descrizione').textContent = casa.descrizione;
    const voci = [null, ...casa.interventi];
    $('interventi').replaceChildren(...voci.map((v, i) => bottone(v ? v.nome : "Com'è oggi", i === 0, () => {
      scelto = v;
      segna($('interventi'), i);
      mostraEsito();
    })));
    mostraEsito();
  }
  $('case').replaceChildren(...window.PREAPE_DEMO.map((c, i) => bottone(c.titolo, i === 0, () => {
    casa = c;
    segna($('case'), i);
    mostraCasa();
  })));
  mostraCasa();
})();
