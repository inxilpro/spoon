#!/usr/bin/env python3
"""Builds a Spoon catalog the size and shape of a real one, for src/scale_tests.blood.

    scripts/scale-catalog.py HOME [FILES] [DRIVES]

Writes HOME/catalog.sqlite with Spoon's own schema (read from src/catalog.blood) and
HOME/expected.tsv, the answers the tests compare Spoon's against, each counted here by SQLite.
FILES defaults to 4,090,312 and DRIVES to 11: 4.2 GB, a `contents` table whose b-tree has four
levels, and one drive of a million files. Those two things are what the catalog engine's
128 MiB limit turns on (see src/lookup.blood), so a smaller catalog passes whatever Spoon does.
More FILES grows the tables and the other drives.

The fifth drive, HDD-005, holds a quarter of the files, a million at most, and is staged: its
contents are queued with a staged copy recorded under HOME/staging, which is never created, so
every one of them reads as deleted from staging. DISC-0001 is verified, DISC-0002 burned and DISC-0003
planned, each with 5% of the contents. A quarter of the files have an extended attribute, and
half as many files again are recorded as left out of the drives' copies.
"""
import hashlib, os, re, sqlite3, sys, time

home = os.path.abspath(sys.argv[1])
files = int(sys.argv[2]) if len(sys.argv) > 2 else 4_090_312
drives = int(sys.argv[3]) if len(sys.argv) > 3 else 11
contents = files * 85 // 100
os.makedirs(home, exist_ok=True)
path = os.path.join(home, "catalog.sqlite")
for old in (path, path + "-wal", path + "-shm"):
    if os.path.exists(old):
        os.remove(old)
con = sqlite3.connect(path)
con.executescript("PRAGMA journal_mode=WAL; PRAGMA synchronous=OFF; PRAGMA cache_size=-400000;")
t0 = time.time()


def step(name, sql, args=()):
    con.execute(sql, args)
    con.commit()
    print(f"{name}: {time.time() - t0:.0f}s", flush=True)


# Spoon's migrations, recorded as pkg/sql records them, so `migrate()` finds nothing to do.
source = open(os.path.join(os.path.dirname(__file__), "..", "src", "catalog.blood")).read()
con.execute("CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL)")
for m in re.finditer(r'pub const SCHEMA_V(\d+): str = (?:"""\n(.*?)\n"""|"([^"\n]*)")', source, re.S):
    up = m.group(2) if m.group(2) is not None else m.group(3)
    con.executescript(up)
    con.execute("INSERT INTO schema_migrations VALUES(?, ?, ?)", (int(m.group(1)), f"catalog_v{m.group(1)}", hashlib.sha256(up.encode()).hexdigest()))
con.commit()

BIG = 5
for i in range(1, drives + 1):
    label = f"HDD-{i:03d}"
    con.execute("INSERT INTO drives(id,label,source,state,files,bytes,added_at,pass_done) VALUES(?,?,?,?,0,0,'2026-12-20T00:00:00Z',1)",
                (i, label, f"/Volumes/{label}", "staged" if i == BIG else "backed_up"))
con.executemany("INSERT INTO discs(id,label,state,capacity,used,created_at,burned_at,verified_at) VALUES(?,?,?,100103356416,99335087392,'2026-12-28T00:00:00Z',?,?)",
                [(1, "DISC-0001", "verified", "2026-12-28T01:00:00Z", "2026-12-28T02:00:00Z"),
                 (2, "DISC-0002", "burned", "2026-12-29T01:00:00Z", None),
                 (3, "DISC-0003", "planned", None, None)])
con.commit()

# File i's drive: the big drive has the ids from the first quarter on; the rest go round the others.
big_files = min(files // 4, 1_022_578)
OTHER = f"(1 + (i % {drives}) - (CASE WHEN 1 + (i % {drives}) = {BIG} THEN 1 ELSE 0 END))"
DRIVE = f"(CASE WHEN i > {files // 4} AND i <= {files // 4 + big_files} THEN {BIG} ELSE {OTHER} END)"
FOLDER = "'Users/someone/Library/Application Support/com.example.app/' || (i % 9973) || '/Cache.db-' || (i % 211) || '/'"
EXT = "(CASE i % 5 WHEN 0 THEN 'jpg' WHEN 1 THEN 'plist' WHEN 2 THEN 'mov' WHEN 3 THEN '' ELSE 'txt' END)"
PATH = f"{FOLDER} || 'item-' || i || (CASE WHEN {EXT} = '' THEN '' ELSE '.' || {EXT} END)"
N = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i < {})"

# Content i came with file i; the files past `contents` hold the first contents' bytes again.
v, b, p = contents * 5 // 100, contents * 10 // 100, contents * 15 // 100
step("contents", N.format(contents) + f"""
INSERT INTO contents(id,sha256,blake3,size,stage_path,disc_path,state)
SELECT i, printf('%064x', i * 2654435761), printf('%064x', i * 40503), 4096 + (i % 100000) * 37,
  CASE WHEN i > {p} THEN ? || '/staging/' || (SELECT label FROM drives WHERE id = {DRIVE}) || '/' || {PATH} END,
  (SELECT label FROM drives WHERE id = {DRIVE}) || '/' || {PATH},
  CASE WHEN i <= {v} THEN 'verified' WHEN i <= {p} THEN 'packed' ELSE 'queued' END
FROM n""", (home,))
step("files", N.format(files) + f"""
INSERT INTO files(id,drive_id,path,size,mtime_ns,content_id,mode,birth_ns,ext)
SELECT i, {DRIVE}, {PATH}, 4096 + (((i - 1) % {contents}) + 1) % 100000 * 37, 1500000000000000000 + i * 1000003, ((i - 1) % {contents}) + 1, 33188,
  1400000000000000000 + i * 1000003, {EXT}
FROM n""")
step("drive counts", "UPDATE drives SET files = (SELECT count(*) FROM files WHERE drive_id = drives.id), bytes = (SELECT COALESCE(sum(size),0) FROM files WHERE drive_id = drives.id)")
PIECE = "INSERT INTO pieces(disc_id,content_id,part,parts,offset,length,disc_path,verified) SELECT ?,id,0,1,0,size,disc_path,? FROM contents WHERE id > ? AND id <= ?"
step("pieces 1", PIECE, (1, 1, 0, v))
# A disc's files are planned in path order, not in the order they were recorded.
step("pieces 2", PIECE + " ORDER BY (id * 7919) % 1000003", (2, 0, v, b))
step("pieces 3", PIECE + " ORDER BY (id * 7919) % 1000003", (3, 0, b, p))
step("xattrs", "INSERT INTO xattrs(file_id,name,value_hex) SELECT id,'com.apple.quarantine','303038333b36353266' FROM files WHERE id % 4 = 0")
step("left_out", N.format(files // 2) + f"""
INSERT INTO left_out(drive_id,path,size,mtime_ns,ext,kind)
SELECT {DRIVE}, 'System/Library/Caches/' || (i % 4999) || '/skipped-' || i || '.cache', 1000 + i % 5000, 1500000000000000000 + i, 'cache',
  CASE i % 3 WHEN 0 THEN 'rule' WHEN 1 THEN 'picked' ELSE 'failed' END
FROM n""")
# Accepted failures that a later pass copied after all: the end of a pass forgets them.
step("copied failures", f"INSERT INTO left_out(drive_id,path,size,mtime_ns,ext,kind) SELECT drive_id, path, size, mtime_ns, COALESCE(ext, ''), 'failed' FROM files WHERE drive_id = {BIG} AND id % 2003 = 0")
step("skipped", N.format(5000) + f"""
INSERT INTO skipped(drive_id,path,reason,files,bytes,kind)
SELECT 1 + (i % {drives}), 'System/Library/Caches/' || (i / 2), CASE i % 4 WHEN 2 THEN 'copy failed: Input/output error' ELSE 'system cache' END, 100, 100000 + i,
  CASE i % 4 WHEN 0 THEN 'rule' WHEN 1 THEN 'picked' WHEN 2 THEN 'failed' ELSE 'damaged' END
FROM n""")
step("files_fts", "INSERT INTO files_fts(rowid, path) SELECT id, path FROM files")
# Each drive's folders, from its paths in order, as Spoon's `build_folders` makes them.
def folder_rows():
    drive, stack = None, []
    def close(until):
        while len(stack) > until:
            prefix, n, b, h = stack.pop()
            up = stack[-1][0] if stack else ""
            yield (drive, up, prefix[len(up):-1] if prefix else "", n, b, h)
    for d, path, size in con.execute("SELECT drive_id, path, size FROM files ORDER BY drive_id, path"):
        if d != drive:
            yield from close(0)
            drive, stack = d, [["", 0, 0, 0]]
        while len(stack) > 1 and not path.startswith(stack[-1][0]):
            yield from close(len(stack) - 1)
        while (cut := path.find("/", len(stack[-1][0]))) >= 0:
            stack.append([path[:cut + 1], 0, 0, 0])
        for f in stack:
            f[1] += 1
            f[2] += size
        stack[-1][3] += 1
    yield from close(0)
rows = list(folder_rows())
con.executemany("INSERT INTO folders(drive_id, parent, name, files, bytes, here) VALUES(?, ?, ?, ?, ?, ?)", rows)
con.execute("INSERT INTO folders_built(drive_id) SELECT id FROM drives")
con.commit()
print(f"folders: {time.time() - t0:.0f}s", flush=True)
for name in ("ext", "size", "mtime", "birth"):
    column = name if name in ("ext", "size") else name + "_ns"
    step(f"files_{name}", f"CREATE INDEX files_{name} ON files({column})")

# What Spoon must answer, counted by SQLite.
one = lambda sql, args=(): con.execute(sql, args).fetchone()[0]
big = one("SELECT label FROM drives WHERE id = ?", (BIG,))
folder = one("SELECT substr(path, 1, length(path) - length(replace(path, rtrim(path, replace(path, '/', '')), ''))) FROM files WHERE drive_id = ? ORDER BY id LIMIT 1", (BIG,))
# A file with the most digits an id has, so a search for its name finds no other; its content
# came with an earlier file and is on DISC-0001.
sample = one("SELECT min(id) FROM files WHERE drive_id = 1 AND id > ?", (contents,))
expected = {
    "big_drive": big,
    "files": files,
    "contents": contents,
    "queued": one("SELECT count(*) FROM contents WHERE state = 'queued'"),
    "verified": one("SELECT count(*) FROM contents WHERE state = 'verified'"),
    "files_drive_1": one("SELECT count(*) FROM files WHERE drive_id = 1"),
    "files_big_drive": one("SELECT count(*) FROM files WHERE drive_id = ?", (BIG,)),
    "staged_big_drive": one("SELECT count(*) FROM files f JOIN contents c ON c.id = f.content_id WHERE f.drive_id = ? AND c.stage_path LIKE ?", (BIG, f"{home}/staging/{big}/%")),
    "queued_big_drive": one("SELECT count(*) FROM contents WHERE state = 'queued' AND disc_path LIKE ?", (big + "/%",)),
    "pieces_disc_1": v,
    "pieces_disc_2": b - v,
    "files_on_disc_1": one("SELECT count(*) FROM files WHERE content_id <= ?", (v,)),
    "files_on_disc_2": one("SELECT count(*) FROM files WHERE content_id > ? AND content_id <= ?", (v, b)),
    "drives_on_disc_2": one("SELECT count(DISTINCT drive_id) FROM files WHERE content_id > ? AND content_id <= ?", (v, b)),
    "drive_1_on_discs_1_2": one("SELECT count(*) FROM files WHERE drive_id = 1 AND content_id <= ?", (b,)),
    "mov_on_drive_1": one("SELECT count(*) FROM files WHERE drive_id = 1 AND ext = 'mov'"),
    "folder": folder,
    "files_in_folder": one("SELECT count(*) FROM files WHERE drive_id = ? AND path LIKE ? AND instr(substr(path, ?), '/') = 0", (BIG, folder + "%", len(folder) + 1)),
    "sample_file": sample,
    "sample_path": one("SELECT path FROM files WHERE id = ?", (sample,)),
    "sample_size": one("SELECT size FROM files WHERE id = ?", (sample,)),
    "sample_sha256": one("SELECT c.sha256 FROM files f JOIN contents c ON c.id = f.content_id WHERE f.id = ?", (sample,)),
    "copied_failures": one("SELECT count(*) FROM left_out l WHERE l.drive_id = ? AND l.kind = 'failed' AND EXISTS (SELECT 1 FROM files f WHERE f.drive_id = l.drive_id AND f.path = l.path)", (BIG,)),
    "failures_big_drive": one("SELECT count(*) FROM left_out WHERE drive_id = ? AND kind = 'failed'", (BIG,)),
    "problems_big_drive": one("SELECT count(*) FROM skipped WHERE drive_id = ? AND kind IN ('failed', 'unreadable', 'damaged')", (BIG,)),
    "unread_paths_big_drive": one("SELECT count(DISTINCT path) FROM skipped WHERE drive_id = ? AND kind IN ('failed', 'unreadable')", (BIG,)),
    "pieces_disc_3": p - b,
    "bytes_disc_3": one("SELECT sum(size) FROM contents WHERE id > ? AND id <= ?", (b, p)),
    "drives_on_disc_1": one("SELECT count(DISTINCT drive_id) FROM files WHERE content_id <= ?", (v,)),
}
with open(os.path.join(home, "expected.tsv"), "w") as out:
    for key, value in expected.items():
        out.write(f"{key}\t{value}\n")
con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
con.close()
print(f"done: {os.path.getsize(path) / 1e9:.1f} GB", flush=True)
