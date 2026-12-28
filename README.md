# spoon

Spoon archives old hard drives to M-Disc Blu-rays on a Mac. It copies each drive to a staging
folder, records every file with its SHA-256 and BLAKE3 hashes in a SQLite catalog, stores each
unique file once, packs the files onto 100 GB discs, burns them with the `hdiutil` that ships
with macOS, and then reads every file back from the disc and checks its hash. A disc that fails
the check becomes a coaster, and its files go onto the next disc.

Spoon is a command-line tool written in [Blood](https://blood-lang.org), which is early
pre-alpha. **Version 0.0.1 has not yet burned a real disc.** It has been tested with a fake
burner that builds and mounts real disc images. See [Before you trust it](#before-you-trust-it).

## Install

You need a Mac with Apple silicon and macOS 15 or later.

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
```

Blood needs Clang 16 or later; the Xcode command-line tools provide it.

## Use

Spoon keeps everything in `~/Spoon` (set `SPOON_HOME` to use another folder): the catalog,
the staging copies, the disc images, and `skip-rules.txt`. That folder needs room for the
largest drive you will copy plus about 200 GB for two disc images.

```sh
spoon doctor                              # burner, disc in the tray, free space
spoon ingest /Volumes/OldDisk -l HDD-001  # copy and hash a drive; unplug it when done
spoon ingest /Volumes/Other -l HDD-002    # more drives fill discs together
spoon burn                                # burn and verify full discs, asking for blanks
spoon burn --finish                       # also burn the last, partly full disc
spoon status                              # what is archived and what is waiting
spoon search tax 2019                     # find files across every drive
```

`ingest` skips folders the operating system owns, such as `/System`, `.Spotlight-V100`,
`pagefile.sys` and `$Recycle.Bin`, but lists each in the catalog with its size. Edit
`~/Spoon/skip-rules.txt` to change the list. Files it cannot read are recorded as skipped and
the copy continues. Running `ingest` again with the same label resumes an interrupted copy.

`burn` waits for you only to insert a blank disc, and posts a macOS notification when it does.
It shows progress for every step, with time left, and says when a step has made no progress
for a minute. Stop it with Ctrl-C or by typing `q` at a prompt; run it again to continue. A
disc that was burning when spoon stopped is treated as a coaster.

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
  on consecutive discs; `cat NAME.part* > NAME` joins them.
- `INVENTORY.tsv`: one line per file with its drive, original path, size, time, SHA-256 and
  BLAKE3, readable with any text tool.
- `catalog.sqlite.gz`: the whole catalog as of that disc, so any recent disc can rebuild the
  index of the archive.
- `README.txt`: how to read all of the above without spoon.

## Before you trust it

Everything up to the laser has run for real: copying, hashing, the catalog, packing, building
UDF 1.50 images with `hdiutil makehybrid`, mounting them, and verifying every file. These steps
have only been simulated and need a real ASUS BW-16D1X-U (or similar) to confirm:

- `drutil status` with a disc in the tray. Spoon parses the format shown in
  [this article](https://smyck.net/2026/09/10/how-to-burn-100-gb-m-disc-blu-rays-on-macos/);
  run `spoon doctor` with a blank disc in and check it reports the disc as blank with about
  93 GiB free.
- `hdiutil burn -noverifyburn -noeject -forceclose -puppetstrings`, its progress output, and
  its exit status on a failed burn.
- macOS mounting the disc after the burn, and `drutil tray eject` afterwards.
- How long a burn and the read-back check take, and how full a 100 GB disc can really be.

For the first real burn, use a 25 GB BD-R and a small trial home:

```sh
export SPOON_HOME=~/SpoonFirstBurn
spoon ingest ~/Documents/SomethingSmall -l FIRST-1
spoon burn --disc-gb 25 --finish
```

Not done yet: building the next image while a disc burns, PAR2 recovery files, a `restore`
command, the native browse and search app, and a second copy of each disc.
