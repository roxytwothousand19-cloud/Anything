# <img src="docs/melon.png" alt="" width="32" height="32"> Anything

Take on Everything: a very fast file search tool for Linux and macOS, written
in Free Pascal / Lazarus. On startup it indexes the whole file system; after
that, results appear as you type. On Linux the index is kept up to date live
through fanotify.

## Building

Requires Free Pascal 3.2.2+ and Lazarus 4.x (`lazbuild`).

```bash
lazbuild anything.lpi                          # Linux, debug
lazbuild --build-mode=Release anything.lpi     # Linux, optimized
./anything
```

On a Mac: `lazbuild --build-mode=macOS anything.lpi` (Cocoa, app bundle).

Core tests (no GUI), including live-update tests, a full scan and timings for
a few searches:

```bash
lazbuild tests/coretest.lpi && tests/coretest [folder]
```

## Searching

All terms must match; case is ignored.

| Input            | Meaning                                          |
|------------------|--------------------------------------------------|
| `word`           | name contains "word"                             |
| `*.pas`  `a?c`   | wildcards, matched against the whole name        |
| `"two words"`    | quotes: spaces are part of the term              |
| `!backup`        | negation: name must *not* contain it             |
| `ext:png;jpg`    | extension is one of these                        |
| `path:src/gui`   | full path contains the text (so does any term with `/`) |
| `file:` `folder:`| files only / folders only                        |

Keys: **Down arrow** moves to the list, **Enter** opens, **Ctrl+Enter** opens
the containing folder, **Esc** returns to the search box, **F5** rebuilds the
index. Click a column header to sort.

## Structure

Each unit does one thing:

```
anything.lpr / .lpi        program and project
src/core/                  no LCL dependency (LazUtils only)
  fileindex.pas            the index: name + parent per entry, folder paths cached
  scanconfig.pas           what gets indexed and what is skipped
  dirreader.pas            reads one folder (opendir/readdir/lstat)
  scanner.pas              multi-threaded file system scan
  wildcard.pas             * and ? matching
  searchquery.pas          parses a query and tests entries against it
  resultsort.pas           sorts results (merge sort), maintains name order
  searcher.pas             runs one search in a background thread
  formatutils.pas          formats sizes, dates and counts
  fswatcher.pas            base class for live updates (platform-neutral)
  fanotifyapi.pas          Linux fanotify bindings (glibc)
  fanotifywatcher.pas      live updates on Linux
  indexupdater.pas         re-reads changed folders and updates the index
src/gui/
  mainwindow.pas / .lfm    the window; only coordinates
tests/coretest.lpr         console tests and benchmark for the core
```

## How it works

- **Index:** each entry stores only its own name and the index of its folder.
  A folder always comes before its contents in the index, so after the scan
  all folder paths are built in a single pass. A full path is then a single
  string concatenation.
- **Scanning:** worker threads take a folder from a shared queue, read it
  without holding a lock (`opendir`/`readdir`/`lstat`, plain POSIX, so macOS
  works too) and add the result in one short locked step. Symbolic links are
  indexed but never followed.
- **Searching:** searches read the index without locks; live updates are only
  applied while no search is running. After the scan the index is sorted by
  name once. A search filters in memory order (cache friendly), marks the
  hits, then walks the name order, so results come out sorted without any
  sorting.
- **GUI:** a virtual list (`OwnerData`) only asks for the visible rows. A
  timer polls the scanner, search thread and watcher; threads never call into
  the GUI.

On a test machine (613,000 entries): scan ±3 s, watcher ready in 0.5 s
(29,800 folders), name searches 5–100 ms, extension or path searches
0.2–0.35 s.

## Live updates (Linux)

After the scan a fanotify watcher starts. It picks one of two modes by itself;
the status bar shows which:

- **Per folder** (default, no privileges needed, kernel 5.13+): one mark per
  folder, up to `/proc/sys/fs/fanotify/max_user_marks` folders (raise it with
  `sysctl fs.fanotify.max_user_marks=...`).
- **Whole file system**: one mark per file system, no limit. Requires root, or
  the capability on the binary: `sudo setcap cap_sys_admin+ep ./anything`.
  Note: `cap_sys_admin` grants the program broad privileges.

How it works:
- For each event fanotify reports the *file handle* of the folder in which
  something changed. At startup the watcher uses `name_to_handle_at` (no
  privileges needed) to build a table from handle to folder in the index.
- The watcher only reports *which* folders changed. The window collects them
  (300 ms after the last event, at most 2 s), stops the running search and
  lets `IndexUpdater` re-read those folders: new entries are added, vanished
  entries are flagged as deleted (folders including everything below them),
  size and date are updated. A folder moved in from elsewhere is read in full
  and watched straight away.
- If fanotify loses events (queue overflow), a full rescan follows.
- Changes made during the initial scan are not seen; F5 rebuilds the index.

`tests/coretest` tests this with real file operations (create, modify, move a
folder in from outside, rename, delete a folder).

## Next steps

- **macOS live updates** with FSEvents (a `TFsWatcher` subclass).
- **Persist the index to disk**, so startup is instant and the index is
  refreshed in the background.
- Regular expression search, size and date filters (`size:>1mb`, `dm:today`).
- Settings for folders to index or skip.
