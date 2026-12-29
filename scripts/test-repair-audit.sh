#!/bin/sh
# Run on macOS with the system Perl and SQLite.
set -eu
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
export SPOON_HOME="$dir"
mkdir "$dir/reference"
mkdir "$dir/staging"
printf xy > "$dir/staging/file"
printf 'x\000' > "$dir/reference/other"
hash=$(shasum -a 256 < "$dir/staging/file" | cut -d' ' -f1)
sqlite3 "$dir/catalog.sqlite" <<EOF
CREATE TABLE drives(id,label);
INSERT INTO drives VALUES(1,'New'),(2,'B');
CREATE TABLE events(id,kind,detail);
INSERT INTO events VALUES(1,'rename','Old'||char(9)||'New');
CREATE TABLE files(drive_id INTEGER,path TEXT,content_id INTEGER);
INSERT INTO files VALUES(1,'a: b',1),(2,'other',1),(2,'unrelated',2);
CREATE TABLE contents(id,sha256,stage_path,state);
INSERT INTO contents VALUES(1,'$hash','$dir/staging/file','packed');
CREATE TABLE pieces(content_id INTEGER,disc_id INTEGER);
CREATE TABLE discs(id,label,state);
INSERT INTO pieces VALUES(1,1);
INSERT INTO discs VALUES(1,'DISC-0001','verified');
EOF
printf '%s\n' 'Old: a: b read cleanly this time; the copy with holes is replaced' 'B: missing read cleanly this time; the copy with holes is replaced' > "$dir/spoon.log"
before=$(shasum "$dir/catalog.sqlite" "$dir/staging/file")
/usr/bin/perl scripts/repair-audit.pl "B=$dir/reference" > "$dir/report"
grep -q 'DISC-0001' "$dir/report"
grep -q 'DIFFERS.*B: other' "$dir/report"
grep -q 'Unresolved: 1' "$dir/report"
grep -q 'Stage matches catalog' "$dir/report"
if grep -q unrelated "$dir/report"; then exit 1; fi
test "$before" = "$(shasum "$dir/catalog.sqlite" "$dir/staging/file")"
printf ab > "$dir/staging/file"
printf xy > "$dir/reference/other"
/usr/bin/perl scripts/repair-audit.pl "B=$dir/reference" > "$dir/report"
grep -q 'Stage DIFFERS' "$dir/report"
grep -q 'Matches.*B: other' "$dir/report"
