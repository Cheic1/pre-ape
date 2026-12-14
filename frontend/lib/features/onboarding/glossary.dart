/// Glossario delle sigle dei risultati (app e report tecnico).
library;

/// Le sigle dei risultati spiegate in parole semplici.
const glossary = <(String, String)>[
  ('EPgl,nren', 'Energia primaria non rinnovabile consumata in un anno per ogni m² '
      '(riscaldamento, acqua calda, raffrescamento, ventilazione): è il numero che decide la classe.'),
  ('EPgl,ren', 'La parte di energia che arriva da fonti rinnovabili (sole, aria della pompa di calore, legna).'),
  ('EPgl,nren,rif,standard', 'Lo stesso valore per l\'edificio di riferimento: una casa uguale ma costruita '
      'con i requisiti di legge del 2019/21.'),
  ('Rapporto', 'EPgl,nren diviso il valore di riferimento: sotto 0,4 è A4, sopra 3,5 è G (DM 26/06/2015).'),
  ('EPH,nd', 'Il calore che serve d\'inverno alla casa, prima dell\'impianto: dipende solo da muri, tetto e finestre.'),
  ('U (trasmittanza)', 'Quanto calore passa attraverso una parete o una finestra: più è bassa, meglio è isolata.'),
  ('Rendimento globale', 'Quanta parte del combustibile diventa calore utile in casa (1 = 100%).'),
  ('Rientro', 'Anni per ripagare l\'intervento col risparmio in bolletta, con o senza incentivo.'),
];
