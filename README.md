# Anything

Take on Everything: een razendsnelle bestandszoeker voor Linux en macOS, in
Free Pascal / Lazarus. Bij het starten wordt het hele bestandssysteem
geïndexeerd; daarna zie je de resultaten terwijl je typt. Op Linux blijft de
index via fanotify live bijgewerkt.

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
  dirreader.pas            één map inlezen (opendir/readdir/lstat)
  scanner.pas              bestandssysteem inlezen met meerdere threads
  wildcard.pas             * en ? matchen
  searchquery.pas          zoekopdracht parsen en items testen
  resultsort.pas           resultaten sorteren (merge sort)
  searcher.pas             één zoekopdracht in een achtergrondthread
  formatutils.pas          grootte, datum, aantallen weergeven
  fswatcher.pas            basis voor live bijwerken (platformonafhankelijk)
  fanotifyapi.pas          Linux fanotify-koppeling (glibc)
  fanotifywatcher.pas      live bijwerken op Linux
  indexupdater.pas         gewijzigde mappen opnieuw inlezen, index bijwerken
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

Op dit systeem (613.000 items): scan ±3 s, watcher klaar in 0,5 s (29.800
mappen), zoeken op naam 5–100 ms, op extensie of pad 0,2–0,35 s.

## Live bijwerken (Linux)

Na de scan start een fanotify-watcher. Die kiest zelf een van twee modi; de
statusbalk laat zien welke:

- **Per map** (standaard, zonder rechten, kernel 5.13+): één markering per
  map. Maximaal `/proc/sys/fs/fanotify/max_user_marks` mappen (hier 65.168;
  verhogen met `sysctl fs.fanotify.max_user_marks=...`).
- **Hele bestandssysteem**: één markering per bestandssysteem, geen limiet.
  Nodig: root, of de capability op het programma:
  `sudo setcap cap_sys_admin+ep ./anything`. Let op: `cap_sys_admin` geeft het
  programma veel rechten.

Hoe het werkt:
- fanotify meldt per gebeurtenis de *file handle* van de map waarin iets
  veranderde. Bij het starten maakt de watcher met `name_to_handle_at` (kan
  zonder rechten) een tabel van handle naar map in de index.
- De watcher meldt alleen *welke* mappen veranderd zijn. Het venster
  verzamelt die (pas 300 ms na de laatste gebeurtenis, uiterlijk na 2 s), stopt
  de lopende zoekopdracht en laat `IndexUpdater` de mappen opnieuw inlezen:
  nieuwe items erbij, verdwenen items gemarkeerd als verwijderd (mappen met
  alles eronder), grootte en datum bijgewerkt. Een map die van buiten
  binnenkomt wordt in zijn geheel ingelezen en meteen ook bewaakt.
- Raakt fanotify gebeurtenissen kwijt (wachtrij vol), dan volgt een volledige
  nieuwe scan.
- Wijzigingen tijdens de eerste scan worden niet gezien; F5 indexeert opnieuw.

`tests/coretest` test dit met echte bestandsoperaties (aanmaken, wijzigen,
map van buiten erin verplaatsen, hernoemen, map verwijderen).

## Volgende stappen

- **macOS live bijwerken** met FSEvents (een `TFsWatcher`-subklasse).
- **Index op schijf** bewaren, zodat starten direct gaat en daarna op de
  achtergrond wordt bijgewerkt.
- Zoeken met reguliere expressies, filters op grootte en datum
  (`size:>1mb`, `dm:today`).
- Instellingen voor mappen om te indexeren of over te slaan.
