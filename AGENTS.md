Spoon is a Blood package (`package.blood`, source in `src/`) that builds the `spoon` command-line
tool (`spoon.main`) and Spoon.app (`spoon.gui.main`, drawn with `pkg/ui`) for archiving drives to
Blu-ray on macOS.
Run `blood guide` for syntax, `blood guide std` for stdlib signatures, and `blood guide list` for all topics.
Run `blood pkg fetch` on a fresh checkout, `blood check` after edits, and `blood test src/` for the tests.
`scripts/build.sh` builds `build/spoon` and `scripts/build-app.sh` builds `build/Spoon.app`
(both need a Mac with Apple silicon).

Layout (all `namespace spoon` except `src/gui/`):
- `main.blood`: the CLI (`Cmd`) and error reporting.
- `ingest.blood`: one pass over a drive (`ingest_locked`): labels and resume checks, the
  same-drive check, picks, skip records, the copy loop and the finish. It calls the three
  files below; `tm_tests.blood` holds its passes over Time Machine disks.
- `copy.blood`: copying and hashing one file into staging with salvage (`copy_and_hash`),
  and writing the catalog in batches (`flush`, `write_batch`). A copy lists each staged file
  in `.copying-LABEL` before writing it, and the next pass deletes the listed files no
  catalog row holds (`clear_leftovers`), which a quit or crash between batches leaves.
- `repair.blood`: mending staged copies on a later pass: reading a damaged file again,
  copying a missing staged copy again, bringing back bytes the archive lost.
- `scan.blood`: listing a drive (`scan`): skip rules, links, empty folders, resource forks.
  On a Time Machine disk (`TM_STORE`, or an APFS disk's snapshots that `tm_snapshots` mounts),
  the scan keeps each Mac's newest complete backup whole and adds from older backups only
  folders and files no newer backup shares (same inode; for files also size and date). A backup
  `tmutil` lists but did not mount (`TmMounts.missing`, in `ingest.blood`) stops the pass for the person to decide,
  and counts as an unreadable folder if they go on; a drive already copied is not touched until
  all of them mount.
- `catalog.blood`: the SQLite schema, drives, files, contents (one row per unique SHA-256), search.
  Write transactions go through `in_tx(|tx| provide { sql.InTx(tx) } { ... })?`, which commits
  when the block returns and rolls back when it fails. Begin one by hand only where it must
  stay open past the block, as the repair that swaps a staged file before its commit does.
  The states a drive, content and disc can be in are the `DRIVE_`, `CONTENT_` and `DISC_`
  constants at the top of the code; use them in Blood and in statements (`state = $DISC_BUILT`),
  never the bare word. Tests keep the words, so they pin what the catalog stores.
  bsqlite holds all a statement reads in memory and fails it (`Error.Internal`) past 128 MiB,
  so read big tables in pages (`PAGE_ROWS`) and never join, group or sort them in SQL (see
  `lookup.blood`). An FTS5 word matching about a million paths fails the same way, so search
  falls back to a scan for such words (`match_scan`). Older catalogs get file types
  from `TypeFill`, which the worker runs while idle. Staged copies and images are recorded by
  full path; `adopt_moved_home` re-points them after the Spoon folder moves, before a copy,
  burn or rename uses them. `left_out` holds one row per file a copy left out (picks, accepted
  failures, skip rules other than the startup-disk `@when` ones), for `skipped:yes` searches,
  which scan it (it has no full-text index); nothing staged, packed or burned reads it.
  `folders` holds each drive's folders with their totals, for browsing: derived from `files`
  and changed in the same transaction as any file added or taken out (`FolderDelta`,
  `apply_folders`), or marked unbuilt in it and built again after, as Skip Deleted does: the
  engine failed Skip Deleted's commit when it also changed a million folder rows. A new way of
  adding or removing files must do one or the other; a drive whose root disagrees with its row
  is built again while idle (`folders_ready`, `build_folders`).
- `lookup.blood`: how Spoon brings the catalog's big tables together in its own code: contents
  and pieces by id (`contents_by_id`, `pieces_by_content`, `held_of`), a disc's pieces a page
  at a time (`pieces_page`). Its header says why and gives the rule: a statement reads one big
  table, by row id or one index, a page or an id range at a time. Follow it for new queries.
- `scale_tests.blood`: every catalog job against a catalog of millions of files that
  `scripts/scale-catalog.py` builds (4.2 GB by default). Skipped unless `SPOON_SCALE_HOME`
  names its folder. Run it after changing any statement on `files`, `contents` or `pieces`:
  the engine's limit depends on table size, so the other tests cannot catch a statement that
  fails on a real catalog. CI skips it; the Scale workflow (`.github/workflows/scale.yml`) runs
  it weekly and on request, off the release path.
- `query.blood`: the typed search syntax (`parse_query`, `Query.text`), file types by extension,
  size and date ranges, and the advanced search's form (`SearchForm`, `form_of`). Pure; tested
  directly.
- `pick.blood`: the pick step between scan and copy: the drive as a size tree, the person's
  picks, and the scan without them. A folder can be skipped with items inside it kept; each item
  follows its nearest mark. Picks are `skipped` rows of kind `picked` (sized by what they leave
  out) and keeps inside them rows of kind `kept`; the next pass (including Archive again on a
  staged drive) starts with them chosen. Pure; tested directly.
- `unstage.blood`: `skip_unstaged` finds a copied drive's files deleted from its staging folder
  and records them as picks, so they are not burned; files with bytes on any disc stay as they are.
- `rename.blood`: renaming a drive: its catalog row, staged copies (`staging/<label>`) and the
  folder of its files not yet placed on a disc. Discs already made keep the old name. A rename
  locks the disc queue and both names against copies and shared-file repairs; `finish_renames` moves a staging folder a stopped
  rename left behind before a copy or burn uses staging.
- `pack.blood`: placing contents on discs and splitting files bigger than a disc. Pure; tested directly.
- `discs.blood`: disc and piece records: planning, settling a verified disc, coasters, and
  marking a verified disc lost (`lose_disc`: files with no other verified copy become `lost`
  and reopen their drives; ingest copies them again through `restage_lost`). A split
  file keeps its first cut: parts waiting for a disc sit in `requeued`, and a file is verified
  only when verified pieces cover every byte.
- `image.blood`: laying out a disc folder (hard links, parts, INVENTORY.tsv, README.txt, catalog copy).
- `burner.blood`: the `Burner` service with `Live` (drutil/hdiutil), `Fake` (real images, no drive)
  and `Sim` (any file system, injected failures) layers.
- `source.blood`: the `Source` service, the drive ingest reads (listing, stats, bytes at an offset,
  metadata, volume identity). `Source.Local` is a drive on this Mac; staging stays on `std.sys.Fs`.
- `filemeta.blood`: the `FileMeta` service (creation time, extended attributes) over `lstat` and
  `listxattr`/`getxattr`, and for a restore `setattrlist`/`setxattr`, and a name's Unicode
  decomposition (`decomposed`); `main` provides the C services, tests use `FileMeta.None`,
  which reads nothing, refuses to set anything and decomposes nothing.
- `restore.blood`: `restore_files` copies a drive's files from discs into a new folder and checks
  them against the catalog, then puts back what else the catalog holds (`restore_meta`:
  resource fork, modified date, attributes, creation date, permissions, in that order), and
  last makes empty folders and links, so nothing is written through a link. What a destination
  refuses is counted by kind (`lack`) and named in the log; nothing after the check stops a
  restore. On a disk that keeps attributes in `._NAME` files (`keeps_twins`: FAT, exFAT) a fork
  stays its `NAME.rsrcfork` file, and a file beside a restored `._NAME` gets no attributes.
- `run.blood`: the `Operator` service (prompts, notifications), read-back verification, `burn_loop`.
  After `settle` commits, `retire_staged` deletes the disc's staged copies, or with Keep Burned
  Files (`keep-burned` in the home) renames them into `burned/`; nothing in the catalog points
  there, and the 1 TB budget (`measure_home`) leaves it out. Open a catalog's file on a mounted
  disc or image through `on_disc`, never `mount/disc_path`: hdiutil writes names decomposed (`é` as `e`
  and an accent), and a mounted disc finds a name in a folder of about 40 entries or more only
  as written, while the catalog can hold it composed.
- `storage.blood`: the 1 TB staging budget, one `Ledger` shared by the copies running at once.
  It keeps a running total of what the home uses: measured with `du` once, then raised by
  every grant. Every 8 GB a copy asks only the disk's free space (`df`), so the 250 GB burn
  reserve holds whatever the total says. The home is measured again only when the total says
  room is short, before a copy waits, and by the worker while nothing runs (`measure_idle`).
  Keep `du` out of a running copy's path: it takes minutes with millions of staged files.
- `label.blood`: what drive and disc labels say, for the NIIMBOT D11 label printer, and partition
  names: volumes on one physical disk are `HDD-007.1`, `HDD-007.2`, … with one label for the
  disk, and `drive:HDD-007` finds them all (`partition_of`). `mac/native_mac.m`
  draws them and prints over Bluetooth LE on a queue of its own, so printing never waits on a job.
  With `SPOON_FAKE_PRINTER=ok` (or `fail`) the app prints to `label-printer.png` instead, for
  testing the print flow without a printer; the window looks a label up on its reader thread.
- `tools.blood`: parsers for drutil, hdiutil and df output, tested against captured output.
- `sim_tests.blood`: whole runs in memory with injected failures.
- `worker.blood`: the app's workers share one catalog writer across four copies, queue edits,
  optical reads and burns. Each runs its job with its
  own `std.sys.Stdio` layer (progress and log lines go to a shared `Board`) and `Operator.Window`
  (prompts wait for the window's Continue or Stop). Practice mode is a separate home and the
  fake burner.
- `web.blood`: the read-only phone progress page. The window writes a `PhoneView` (`phone_view`)
  each poll; `web_server` serves it on every address but only to phones on a private network
  (`phone_peer_ok`), at a secret path, many requests side by side so a quiet one holds up none.
  `web_watch` finds the Mac's Bonjour name (`local_host`, so a bookmark survives a new address),
  address and firewall state on its own thread, and `web_measure` sizes staging and images.
  While the page is on, `Native.keep_awake` keeps App Nap off and, during jobs, idle sleep.
  Off until turned on in Settings.
- `kit/` (`namespace spoon.kit`): the window's component library: colours, text styles,
  buttons, toolbars, switches, sidebar items and jobs, banners, sections, tables, and the
  Settings window's tabs and rows. It knows nothing of `App` or `Msg`; change the look here.
- `app.blood`, `app_view.blood`, `browse.blood`: the window's state and updates, its drawing,
  and the catalog queries for browsing. The window's timed catalog refresh runs on a reader thread
  (`catalog_reader`, asked through `Refresh`). Keep label lookups on `label_reader` so a big search cannot delay printing,
  and `mount`/diskutil on `volume_reader`. The window opens before the catalog is read (`App.loaded`) and its
  connection opens `trusted`, since checking the whole file reads all of it; nothing it waits for at launch or quit
  may walk the catalog or a folder. `gui/main.blood` (`spoon.gui.main`) starts the app.
  `mac/` holds Info.plist and the icon.

Every long step reports progress through `Progress` (`progress.blood`); keep it that way, and keep
the stall notice. Do not commit real catalogs, drive serials, or personal paths; this repository
is public. Every push to `main` ships as the next version, so push only finished, checked work,
straight to `main` without a pull request, and never edit version lines or push tags; see
`Documentation/RELEASING.md`.
