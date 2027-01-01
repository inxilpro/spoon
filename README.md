# spoon

Spoon archives old hard drives to M-Disc Blu-rays on a Mac. It copies each drive to a staging
folder, records every file with its SHA-256 and BLAKE3 hashes in a SQLite catalog, stores each
unique file once, packs the files onto 100 GB discs, burns them with the `hdiutil` that ships
with macOS, and then reads every file back from the disc and checks its hash. A disc that fails
the check becomes a coaster, and its files go onto the next disc.

Spoon is a Mac app and a command-line tool, both written in [Blood](https://blood-lang.org),
which is early pre-alpha. Keep independent copies. See [Before you trust it](#before-you-trust-it).

## The app

You need a Mac with Apple silicon and macOS 15 or later. Download
[Spoon.dmg](https://github.com/inxilpro/spoon/releases/latest/download/Spoon.dmg), open it, and
drag Spoon to Applications. It is signed and notarized.

- **Archive** lists the drives mounted under `/Volumes`. Pick one, give it a label (Spoon
  suggests `HDD-001`, `HDD-002`, …; write it on the drive), and press Start scanning. A drive
  with several partitions shows each one as a volume; Spoon names them after one drive
  (`HDD-007.1`, `HDD-007.2`, …), and Print label makes one label for the drive that lists them
  all. The form shows the drive's name and the partition's number apart: type the name once,
  such as `Super_Duper_2008`, and each partition gets `.1`, `.2`, … after it. Each partition is
  archived and listed on its own. To rename a drive later, also after it is copied or burned,
  open it in the Catalog and press Rename, or run `spoon rename`. After the
  scan, Spoon shows the drive's folders and files biggest first, the way DaisyDisk does: open
  folders, tick anything you don't need (old video, render files), see how much that saves, and
  press Start copying, or Copy everything to skip nothing. Nothing is skipped unless you tick it.
  To keep a few things from a folder you skip, open it and untick them; only those are copied from it.
  Untick "let me choose" on the form to copy without stopping. Spoon copies and hashes the rest.
  Burning starts only when you choose Burn full discs under Discs; a copy that runs out of
  staging space waits, and macOS shows a notification asking for a burn. Copying and burning
  can run together. Once the copy
  finishes without errors, you can eject the source and connect another drive, even while
  Spoon is burning. What you skipped stays listed in the catalog with its size;
  Archive again on a copied drive shows it still ticked, and copies whatever you untick. When a
  disc needs you, the window says what to do (insert a blank, put a disc back for checking)
  with Continue and Stop buttons, and macOS shows a notification. When less than a full disc is
  waiting, Burn everything queued now burns it anyway. A disc that is planned but not burned
  yet can be put back in the queue: its image is deleted and its files wait for a full disc.
- **Catalog** searches every drive by name, drive, disc, file type, size and date, and browses
  each drive folder by folder, showing where every file is (which disc, or waiting for one)
  and what was skipped. Advanced search builds a search with pickers and shows it typed out
  (see [Search](#search)); click a result to open its folder.
- **Verify existing disc** on Archive checks a mounted disc without burning anything. You can
  also click Verify next to a disc in Disc history to request it by label.
- **Lost or damaged…** next to a verified disc in Disc history takes back what that disc
  proved. Files that are on no other verified disc show as not archived, and their drives ask
  to be archived again: connect each one and Spoon copies those files for a new disc. For a
  drive you no longer have, archive it without them. Files on other verified discs stay
  archived.
- **Restore** in Catalog copies a search result, file, folder or drive into a new folder at
  the location you choose, with each file's dates, permissions, tags and other attributes,
  resource forks, links and empty folders. Insert the requested discs as prompted.
- **Practice mode** uses a separate catalog in `~/Spoon/Practice` and the fake burner, which
  builds and checks real disc images but never writes a disc. Try a whole drive there first.
- **Linux companion**, on Archive, reads drives the Mac cannot (ext4, XFS, Btrfs, RAID and
  more) from a Linux computer on your network, over SSH, without writing to them. Spoon shows
  the install command to run there once with sudo. When the companion's spoon-agent is older
  than Spoon, Update companion downloads the matching release, checks it against the
  release's checksum and replaces it, keeping the trusted host key and Spoon's access as they
  are. Agents before 0.0.34 cannot update themselves, so run the install command once more on
  those. A drive Spoon left mounted there, such as after a dropped connection, has an Unmount
  button. Unmount waits for copies from that volume, and Update waits for all copies from
  that companion. Drives Spoon cannot archive
  wait behind View unreadable drives at the bottom of the list.
- **Phone progress page**, at the bottom of Archive, lets a phone on the same home network
  follow along: each job's step, percent and time left, the file or disc it is on, whether
  Spoon is waiting for you (a blank disc, what to skip), stalls and errors, recent drives and
  discs, and how much space staging uses. It updates every few seconds and changes nothing.
  It is off until you turn it on; then scan the QR code or open the address shown, and
  bookmark it. The address names the Mac by its network name (such as
  `http://Chris-Mac-mini.local:8642/…`), so it stays the same when you turn the page off and
  on, restart or update Spoon, or the router gives the Mac a new address; Settings also
  shows the address itself, for a phone that cannot find the Mac by name. The page answers
  only phones on a private network (192.168.x, 172.16-31.x or 10.x), never the internet, and
  its address carries a secret, since it shows drive and file names. New link changes the
  secret, so old links stop working. While the page is on, Spoon keeps updating it with the
  display asleep and keeps the Mac awake during copies and burns. When the phone cannot
  reach the Mac, the page says so, and Settings says when the Mac's firewall blocks phones
  and when a phone last loaded the page. The setting is kept in `~/Spoon/phone-page.txt`.

Each run's log is in `~/Spoon/spoon.log` (or `~/Spoon/Practice/spoon.log`). Quitting while
Spoon copies resumes the copy next time; quitting while it burns ruins that disc, so the app
asks first.

## Image a failing drive first

If a drive clicks, repeatedly spins down or has irreplaceable data, power it off and consider
professional recovery. Otherwise, for a drive showing read errors, use the Debian 13 mini to
copy readable sectors first, before scanning folders or waiting for discs. The companion
installer includes `spoon-rescue`. Run it as a local administrator on the mini, not through
Spoon's restricted SSH account. From a source checkout you can run `sudo scripts/spoon-rescue`
with `gddrescue`, `python3` and `util-linux` installed.

Use `lsblk -o NAME,SIZE,MODEL,SERIAL,MOUNTPOINTS` to identify the **whole unmounted source**.
Mount a separate trusted, healthy ext4 or XFS disk for the destination. It needs room for the
entire source capacity plus the map, even if only a few files matter. A 4 TB disk needs over
4 TB free on the mini, separate from the Mac's rolling budget. Do not start Archive on the
original while imaging. Substitute your actual device, label and destination in this example:

```sh
sudo spoon-rescue copy HDD-017 /mnt/healthy /dev/sdb
sudo spoon-rescue status HDD-017 /mnt/healthy
```

The first pass avoids scraping bad sectors. Ctrl-C stops it. Repeat `copy` to resume with
the same source and destination. Keep the disk connected: if its adapter hides the disk's
worldwide name, reconnecting or rebooting invalidates its identity. Never swap drives in a
powered dock during recovery. If more reads are safe, `retry` in place of `copy` scrapes
remaining areas and requests one retry pass. A failed read leaves a gap even when ddrescue
exits successfully. Spoon refuses to attach incomplete images. Keep `Spoon-rescue-HDD-017/`
intact for further recovery. Nothing deletes the image or map automatically.

After zero unread bytes, disconnect the source so the companion sees only one copy of its
filesystem UUID. Attach the image read-only, archive its supported volumes from Spoon's
drive list, then detach after Spoon has unmounted them:

```sh
sudo spoon-rescue attach HDD-017 /mnt/healthy
# After archiving and unmounting all volumes:
sudo spoon-rescue detach HDD-017 /mnt/healthy
```

The map records sector reads, not file integrity or disc verification. Keep the original and
image until you have verified your archive and a second independent copy.

## Install the command-line tool

The command line and the app share the same catalog in `~/Spoon`.

```sh
curl -fsSL -o /tmp/spoon.zip https://github.com/inxilpro/spoon/releases/latest/download/spoon-macos-arm64.zip
unzip -o /tmp/spoon.zip -d /tmp/spoon
mkdir -p ~/.local/bin && mv /tmp/spoon/spoon ~/.local/bin/
spoon --version
```

If `spoon` is not found, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`. The binary
is signed and notarized.

### Build from source

```sh
curl -fsSLO https://raw.githubusercontent.com/anomalyco/blood/HEAD/tools/install/install.sh
sh install.sh --version 0.0.25
export PATH="$HOME/.blood/bin:$PATH"
git clone https://github.com/inxilpro/spoon && cd spoon
blood pkg fetch
blood test src/
scripts/build.sh          # writes build/spoon, ad hoc signed
scripts/build-app.sh      # writes build/Spoon.app, ad hoc signed
```

Blood needs Clang 16 or later; the Xcode command-line tools provide it.

## Use

Spoon keeps everything in `~/Spoon` (set `SPOON_HOME` to use another folder): the catalog,
the staging copies, the disc images, and `skip-rules.txt`. To move the folder, quit Spoon and
move all of it; the next copy or burn finds the staged files and images where they are now. For a drive larger than the Mac's
available storage, turn on **1 TB storage budget** under Discs before starting in the app.
Spoon measures its folder and available space, leaving 250 GB for image preparation and
catalog growth. This is a working budget, not a filesystem quota. Practice images also use
space and stay on disk. Restore destinations and separate catalog exports need their own space.

Keep the source connected while the copy waits. Choose **Burn full discs** and insert blanks when asked. Verified files
release space automatically, and the same pass resumes without rescanning. If a partial disc
is blocking the next file, choose **Burn everything queued now**. A single file must fit in staging
(less than 750 GB with the budget on), even if Spoon will split it across discs. Check
**Show copy problems** before accepting omissions. The CLI honors the same budget but stops
at the limit: run `spoon burn` and repeat the same ingest command to resume.

To keep a copy of what is already on discs, turn on **Keep Burned Files** in Settings ›
General (or create an empty `keep-burned` file in the Spoon folder for the CLI). After a disc
verifies, Spoon moves its staged files into `burned/`, laid out like `staging/`, instead of
deleting them; **Show in Finder** beside the switch opens that folder. The move is a rename on
the same disk, so it copies nothing; a file that cannot be moved stays in `staging/` and the
log says so. Renaming a drive renames its folder in `burned/` too. Burned files do not count toward the 1 TB budget, but they
still use disk space: when the disk fills, copies wait (or the CLI stops) and say so, and
deleting files from `burned/` frees the room. Spoon never reads them again, so delete them
whenever you like.

```sh
spoon doctor                              # burner, disc in the tray, free space
spoon ingest /Volumes/OldDisk -l HDD-001  # copy and hash a drive; unplug it when done
spoon ingest /Volumes/Other -l HDD-002    # more drives fill discs together
spoon burn                                # burn and verify full discs, asking for blanks
spoon burn --finish                       # also burn the last, partly full disc
spoon status                              # what is archived, waiting, or could not be read
spoon export-catalog --to /Volumes/Backup # checked snapshot in a new folder
spoon check-disc DISC-0001                # recheck an existing disc
spoon restore HDD-001 Photos/ --to "$HOME/Documents"
spoon search tax 2019                     # find files across every drive (see Search below)
spoon accept-failures HDD-001             # archive a drive without files it could not read
spoon coaster DISC-0007                   # give up on a burned disc that will not mount
spoon lost DISC-0003                      # a verified disc is gone or unreadable; copy its files again
spoon requeue DISC-0008                   # undo a disc not burned yet; its files wait again
spoon rename Super_Duper_2008 Super_Duper_2008.1  # give a drive a new label
```

Renaming a drive moves its catalog entry, its staging folder, and the folder its files get on
discs not made yet. Discs already made keep the old name in their own `INVENTORY.tsv` and
catalog copy, which cannot change; Spoon's catalog finds their files under the new name, and
checking and restoring them work as before. You can rename a drive or skip deleted files
while other drives copy. Finish or pause work on that drive first. These changes also wait
for the disc queue because different drives can share the same staged file.

### Search

`spoon search` and the Catalog's search box take the same searches. Words match the starts of
words in paths (`tax 2019` finds `Taxes/2019 return.pdf`); put a phrase in quotes. Filters
narrow it down:

| Filter | Example | Matches |
|---|---|---|
| `drive:` | `drive:HDD-001`, `drive:HDD-007` | files copied from that drive, or from every partition of HDD-007 (HDD-007.1, HDD-007.2, …) |
| `disc:` | `disc:DISC-0003` | files with bytes on that disc |
| `type:` | `type:image` | a kind: image, video, audio, document, text, archive, code or font |
| `ext:` | `ext:psd` | an extension |
| `mime:` | `mime:text/markdown`, `mime:image/*` | a MIME type, by extension |
| `size:` | `size:>1GB`, `size:<=500KB`, `size:1MB..10MB` | sizes, in decimal units |
| `modified:` | `modified:<2010`, `modified:2008-06`, `modified:2005..2009` | when it last changed |
| `created:` | `created:>=2015-01-01` | when it was created, where the drive recorded it |

Every term must match. `OR` (or `or`) joins the terms beside it, and a comma does the same
within one filter: `type:image OR mime:text/markdown drive:HDD-001` finds images and Markdown
files on HDD-001, and so does `type:image,text/markdown drive:HDD-001`. `<2010` means before
2010, `<=2010` up to the end of 2010, `>2010` from 2011, and `2005..2009` both years and those
between; dates are in UTC. File types come from extensions. A catalog made before Spoon could
search by type learns its files' types once: the app does it while it has no job, and
`spoon search` does it the first time a search needs it.

`ingest` skips things the operating system rebuilds, such as `.Spotlight-V100` and
`$Recycle.Bin`, on every drive. System folders such as `/System`, `/Windows` and `/dev` are
skipped only on a drive that looks like that system's startup disk (`/System` only when
`/System/Library/CoreServices` exists, and so on), so a data drive keeps its own `dev` folder.
On a Mac startup disk that also means `/Applications`, Xcode, the printer drivers, loops and
other content Apple installs in `/Library`, and the Unix system files in `/usr`. Everything a
person adds outside their home folder stays, such as `/usr/local`, fonts, and web roots.
Changing the rules while a drive is half copied is safe: files already copied stay archived.
Before copying, it prints what it will leave out, biggest first, and the catalog lists each
item with its size. The defaults also skip developer folders and caches, such as `node_modules` on every drive, `vendor` where it holds `autoload.php`, `~/.npm`, Homebrew's `/opt/homebrew`, and Docker's data. Edit `~/Spoon/skip-rules.txt` to change the rules.

`ingest` reads each file once, writing the staged copy and computing both hashes from the same
bytes, and checks the size it read against the size the drive listed. A file it cannot read is
listed and the copy continues; the drive then stays unfinished, and running `ingest` again
retries those files. If they still cannot be read, `spoon accept-failures LABEL` archives the
drive without them. If staging fills up or the drive disappears, `ingest` stops; run the same
command again to resume. A resumed copy checks that the drive is the same one (its volume
UUID, and the size and date of every file already copied) and that the staged copies are
still there. Symbolic links, empty folders, and names that differ only by case are recorded in
the catalog; a classic Mac file's resource fork is copied beside it as `NAME.rsrcfork`.

`burn` checks each disc image against the catalog before it asks for a blank disc, so a
damaged staged file stops the run instead of costing a disc. When more than a few staged
files are missing altogether and their drive is not connected, it asks before it burns a disc
without them, since that usually means the staging folder moved. Otherwise it waits for you
only to insert a blank disc, and posts a macOS notification when it does. It shows progress for every step,
with time left, and says when a step has made no progress for a minute. Stop it by typing `q`
at a prompt, or with Ctrl-C; run it again to continue. Ctrl-C during a burn stops spoon but
not the burn: the next run waits for the drive and checks that disc. Only one `burn` and one
`ingest` run at a time from the command line, but an `ingest` can run while a `burn` does.
The app can copy four drives while it checks or restores a disc and edits the catalog.
Checking, restoring and burning take turns using the optical drive.

Keep the original until you have a second copy. After the last verification, export the
catalog to a different device. Each disc's snapshot predates its own verification and any
later duplicate paths. Set `SPOON_HOME` to the exported folder to search that snapshot.

### Time Machine disks

Spoon recognizes a Time Machine backup disk and archives it differently: an older (HFS+) disk
has a `Backups.backupdb` folder at its root, and a newer (APFS, macOS 11 or later) disk has
`backup_manifest.plist` there. Archive the whole disk, in the app or with
`spoon ingest "/Volumes/Time Machine" -l TM-001`:

- Each Mac's newest complete backup is copied whole, without the apps, system folders and
  caches a Mac startup disk's rules leave out, on both its system and its data volume.
  Unfinished backups are left out.
- Older backups add only what changed or was deleted since. Time Machine keeps an unchanged
  folder or file as one item in every backup, and Spoon reads and catalogs it once, under the
  newest backup that has it. So restoring an older backup's folder brings back only what was
  different in that backup; restore the newest backup for everything as it was then.
- On an APFS disk each backup is a snapshot. Spoon asks Time Machine to mount them all,
  read-only, under `/Volumes/.timemachine`, and catalogs paths such as
  `2024-03-06-095440.backup/2024-03-06-095440.backup/Data/Users/...`. When Time Machine
  lists a backup that it did not mount, Spoon asks before it copies anything: stop and
  connect the disk again, or go on without that backup, which then counts as a copy problem
  until a later pass copies it or you archive the drive without it. A drive that is already
  copied stays as it is until every backup mounts; archiving it again then copies a backup
  its copy never had.
- macOS lets only apps with Full Disk Access read the backups. In System Settings, open
  Privacy & Security, then Full Disk Access, and turn it on for Spoon, or for the terminal app
  that runs `spoon`. Without it, Spoon stops and says so.
- Connect the disk to the Mac, not a companion: Linux cannot read the folders Time Machine
  shares between backups.

A network backup is a `.sparsebundle` disk image; open it on the Mac, and archive the disk it
mounts the same way. Keep the Time Machine disk until its discs are verified.

### Try it without burning

The fake burner builds the real images and checks them, but writes each "disc" to
`~/Spoon/fake-discs` instead of a Blu-ray. Use a separate home for the trial:

```sh
export SPOON_HOME=~/SpoonTrial
spoon ingest ~/Pictures/SomeFolder -l TRIAL-1
spoon burn --fake --finish --disc-bytes 2000000000   # 2 GB "discs", so big files get split
open ~/SpoonTrial/fake-discs                          # double-click a .dmg to look inside
```

Delete `~/SpoonTrial` afterwards.

## What is on each disc

- Every file under a folder named for its drive (`HDD-001/Users/...`), with its original
  modification time. Files bigger than a disc are split into `NAME.part001`, `NAME.part002`, …
  across discs (a part cut again later becomes `NAME.part002a`, `NAME.part002b`);
  `cat NAME.part* > NAME` joins them.
- `INVENTORY.tsv`: one line per file with its drive, original path, size, time, SHA-256 and
  BLAKE3, readable with any text tool.
- `catalog.sqlite.gz`: the whole catalog as of that disc, so any recent disc can rebuild the
  index of the archive.
- `README.txt`: how to read all of the above without spoon.

## Checking and restoring

Eject and reinsert the disc. Spoon checks the portable SQLite database, compares its pieces
with INVENTORY.tsv and reads and hashes every file or part. With a local verification record
it also checks the hashes of the catalog, inventory, README and any recorded XATTRS.tsv, and
logs the result separately from the original burn. Without that record the check establishes
internal consistency only. A recheck never changes a burn's state or deletes staged files.

Restore uses the local catalog. Pass an exact original file path, a folder ending in `/`, or
`.` for the entire drive. Use an existing absolute destination. Spoon makes a new **Spoon Restore**
folder there, assembles split files by byte offset, recreates duplicates, checks the output
against the original SHA-256 and sets modification times. It reports skipped, damaged and
unverified items. If interrupted, treat the output as incomplete and start a fresh restore.

Once every file is checked, restore puts back what else the catalog holds about each one: its
resource fork (from the `NAME.rsrcfork` file on the disc, which then goes away), extended
attributes such as Finder info and tags, creation date, and who may read, write and run it.
Last it makes the drive's empty folders and symbolic links, each pointing where it did. Three
attributes are left off on purpose, because they record what the old Mac decided about a file
and not the file itself: `com.apple.quarantine` (downloaded, ask before opening),
`com.apple.macl` and `com.apple.provenance`.

A destination that cannot take something still gets the files, and the restore log says what
it could not put back and why: every link, empty folder and resource fork by name, the first
few files of each other kind, and a count of each on the last line. An exFAT or FAT disk keeps
no permissions, and macOS keeps attributes there in a `._NAME` file beside each file. Spoon
does not put a resource fork into such a file, where it could not check it, so the fork stays
beside its file as `NAME.rsrcfork`. The catalog holds nothing about folders themselves or
about who owned a file, so folder dates and permissions, owners, and set-user-ID bits do not
come back, and a hard link comes back as a file of its own. This is file recovery, not a
bootable clone.

## Before you trust it

After your first burn, reinsert the disc, verify it and restore a few files to compare with
the originals. On your own burner, check:

- `drutil status` with a disc in the tray. Spoon parses the format shown in
  [this article](https://smyck.net/2026/09/10/how-to-burn-100-gb-m-disc-blu-rays-on-macos/);
  run `spoon doctor` with a blank disc in and check it reports the disc as blank with about
  93 GiB free.
- `hdiutil burn -noverifyburn -noeject -forceclose -puppetstrings`, its progress output, and
  its exit status on a failed burn.
- A burn carrying on after Ctrl-C. Spoon runs `hdiutil` so it ignores Ctrl-C and writes its
  progress to a file; this was checked with the fake burner's `hdiutil convert`, not a burn.
- macOS mounting the disc after the burn with the disc's label as its volume name (spoon
  refuses to check a disc with another name), and `drutil tray eject` afterwards.
- How long a burn and the read-back check take, and how full a 100 GB disc can really be.

For the first real burn, use a 25 GB BD-R and a small trial home:

```sh
export SPOON_HOME=~/SpoonFirstBurn
spoon ingest ~/Documents/SomethingSmall -l FIRST-1
spoon burn --disc-gb 25 --finish
```

Not done yet: building the next image while a disc burns, PAR2 recovery files, and a second copy of each disc.
