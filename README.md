# Anything

Take on Everything: een razendsnelle bestandszoeker voor Linux en macOS, in
Free Pascal / Lazarus. Bij het starten wordt het hele bestandssysteem
geïndexeerd; daarna zie je de resultaten terwijl je typt.

## Bouwen

Nodig: Free Pascal 3.2.2+ en Lazarus 4.x (`lazbuild`).

```bash
lazbuild anything.lpi                          # Linux, debug
lazbuild --build-mode=Release anything.lpi     # Linux, geoptimaliseerd
./anything
```

Op een Mac: `lazbuild --build-mode=macOS anything.lpi` (Cocoa, app-bundle).

Tests van de kern (zonder GUI), inclusief een scan en timing van een paar
zoekopdrachten:

```bash
lazbuild tests/coretest.lpi && tests/coretest [map]
```

## Zoeken

Alle termen moeten passen, hoofdletters maken niet uit.

| Invoer           | Betekenis                                        |
|------------------|--------------------------------------------------|
| `woord`          | naam bevat "woord"                               |
| `*.pas`  `a?c`   | jokertekens, op de hele naam                     |
| `"twee woorden"` | aanhalingstekens: spaties horen bij de term      |
| `!backup`        | negatie: naam mag het níet bevatten              |
| `ext:png;jpg`    | extensie is een van deze                         |
| `path:src/gui`   | volledig pad bevat de tekst (term met `/` ook)   |
| `file:` `folder:`| alleen bestanden / alleen mappen                 |

Toetsen: **pijl omlaag** naar de lijst, **Enter** opent, **Ctrl+Enter** opent
de map, **Esc** terug naar het zoekveld, **F5** index opnieuw opbouwen. Klik op
een kolomkop om te sorteren.

## Opbouw

Elke unit doet één ding:

```
anything.lpr / .lpi        programma en project
src/core/                  geen LCL-afhankelijkheid (alleen LazUtils)
  fileindex.pas            de index: naam + ouder per item, mappaden gecachet
  scanconfig.pas           wat er geïndexeerd en overgeslagen wordt
  scanner.pas              bestandssysteem inlezen met meerdere threads
  wildcard.pas             * en ? matchen
  searchquery.pas          zoekopdracht parsen en items testen
  resultsort.pas           resultaten sorteren (merge sort)
  searcher.pas             één zoekopdracht in een achtergrondthread
  formatutils.pas          grootte, datum, aantallen weergeven
src/gui/
  mainwindow.pas / .lfm    het venster; coördineert alleen
tests/coretest.lpr         console-tests en benchmark van de kern
```

## Hoe het werkt

- **Index:** elk item bewaart alleen zijn naam en de index van zijn map. Een
  map komt altijd vóór zijn inhoud in de index, dus na de scan worden alle
  mappaden in één doorgang opgebouwd. Een volledig pad is dan één
  samenvoeging.
- **Scannen:** werkthreads nemen een map uit een gedeelde wachtrij, lezen die
  zonder lock in (`opendir`/`readdir`/`lstat`, puur POSIX, dus ook macOS) en
  voegen het resultaat in één korte gelockte stap toe. Symbolische links worden
  geïndexeerd maar niet gevolgd.
- **Zoeken:** de index wordt na de scan niet meer veranderd, dus zoeken leest
  zonder locks. Na de scan wordt de index één keer op naam gesorteerd. Een
  zoekopdracht filtert in geheugenvolgorde (goed voor de cache), markeert de
  treffers en loopt dan de naamvolgorde af. Zo komen de resultaten gesorteerd
  binnen zonder dat er gesorteerd hoeft te worden.
- **GUI:** een virtuele lijst (`OwnerData`) vraagt alleen de zichtbare regels
  op. Een timer peilt scanner en zoekthread; threads roepen nooit de GUI aan.

Op dit systeem (613.000 items): scan ±3 s, zoeken op naam 5–100 ms, op
extensie of pad 0,2–0,35 s.

## Volgende stappen

- **Live bijwerken:** nu bouw je de index opnieuw op met F5. Linux: `fanotify`
  (kernel 5.1+, vereist root voor het hele bestandssysteem) of `inotify`
  per map. macOS: FSEvents.
- **Index op schijf** bewaren, zodat starten direct gaat en daarna op de
  achtergrond wordt bijgewerkt.
- Zoeken met reguliere expressies, filters op grootte en datum
  (`size:>1mb`, `dm:today`).
- Instellingen voor mappen om te indexeren of over te slaan.
