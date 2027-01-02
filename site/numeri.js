// «Il sito in numeri»: visite degli ultimi 30 giorni, lette dal server
// (/api/v1/sito/statistiche, aggregati Umami). Se i dati non ci sono la
// sezione resta nascosta.
(function () {
  var sezione = document.getElementById('numeri');
  if (!sezione || !window.fetch) return;
  var numero = new Intl.NumberFormat('it-IT');

  function campo(nome) { return sezione.querySelector('[data-visite="' + nome + '"]'); }

  function quando(iso) {
    var d = new Date(iso);
    if (isNaN(d)) return '';
    return 'il ' + d.toLocaleDateString('it-IT', { day: 'numeric', month: 'long' }) +
      ' alle ' + d.toLocaleTimeString('it-IT', { hour: '2-digit', minute: '2-digit' });
  }

  fetch('/api/v1/sito/statistiche', { headers: { Accept: 'application/json' } })
    .then(function (r) { return r.ok ? r.json() : null; })
    .then(function (d) {
      if (!d || !(d.visitatori > 0)) return;
      ['visitatori', 'pagine_viste', 'clic_accedi'].forEach(function (k) {
        campo(k).textContent = numero.format(d[k] || 0);
      });
      campo('giorni').textContent = d.giorni;
      campo('aggiornato_il').textContent = quando(d.aggiornato_il);

      var fonti = (d.provenienze || []).slice(0, 6);
      var totale = fonti.reduce(function (s, f) { return s + f.visite; }, 0);
      if (totale > 0) {
        var lista = campo('provenienze');
        fonti.forEach(function (f) {
          var quota = Math.round((f.visite / totale) * 100);
          var li = document.createElement('li');
          li.className = 'provenienza';
          var nome = document.createElement('span');
          nome.className = 'provenienza__nome';
          nome.textContent = f.nome;
          var valore = document.createElement('span');
          valore.className = 'provenienza__valore';
          valore.textContent = quota + '%';
          valore.title = numero.format(f.visite) + (f.visite === 1 ? ' visita' : ' visite');
          var barra = document.createElement('span');
          barra.className = 'provenienza__barra';
          barra.setAttribute('aria-hidden', 'true');
          var riempimento = document.createElement('span');
          riempimento.style.width = Math.max(quota, 2) + '%';
          barra.appendChild(riempimento);
          li.append(nome, valore, barra);
          lista.appendChild(li);
        });
        campo('blocco-provenienze').hidden = false;
      }
      sezione.hidden = false;
    })
    .catch(function () { /* niente numeri: la sezione resta nascosta */ });
})();
