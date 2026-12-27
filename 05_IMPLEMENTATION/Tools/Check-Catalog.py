"""Smoke-test the catalog SQL with synthetic data, without opening any user files."""
from pathlib import Path
import re
import sqlite3

source = Path(__file__).resolve().parents[1] / 'Packages/Sources/AuroraDatabase/AuroraDatabase.swift'
swift = source.read_text(encoding='utf-8')
steps = re.findall(r'migrator.registerMigration\("([^"]+)"\).*?try db.execute\(sql: """(.*?)"""', swift, re.S)
assert [name for name, _ in steps] == ['v1_initial', 'v2_hidden_and_recently_deleted', 'v3_photo_review', 'v4_discovery', 'v5_removed_items']
if not __debug__:
    raise RuntimeError('Run without -O so assertions are active.')

db = sqlite3.connect(':memory:')
db.execute('PRAGMA foreign_keys=ON')
for name, sql in steps:
    db.executescript(sql)
    if name.startswith('v2'):
        db.execute("INSERT INTO indexed_folders(volume_uuid,relative_root_path,canonical_path) VALUES ('X','img','/img')")
        db.execute("""INSERT INTO media_items(folder_id,volume_uuid,relative_path,canonical_path,
                      file_name,media_type,added_at,rating) VALUES(1,'X','img/a','/img/a','a','photo',0,4)""")
assert db.execute('SELECT rating FROM media_items').fetchone() == (4,)
flag_sql, version_sql = re.findall(r'try db.execute\(sql: "(INSERT INTO (?:review_flags|recipe_versions)[^"]+)"', swift)
for flag in ['pick', 'reject']:
    db.execute(flag_sql, (1, flag))
    assert db.execute('SELECT flag FROM review_flags').fetchall() == [(flag,)]
db.execute(version_sql, (1, 'Day', '{}'))
for query, params in [(flag_sql, (1, 'bad')), (version_sql, (1, 'day', '{}')), (version_sql, (2, 'Night', '{}'))]:
    try:
        db.execute(query, params)
    except sqlite3.IntegrityError:
        continue
    raise AssertionError('Invalid insert accepted')
store = re.search(r'INSERT OR IGNORE INTO discovery\(id,.*?missing_at IS NULL', swift, re.S).group()
params = (12, 'asset', 1, '/img/a', None, 0)
for change in ['hidden_at=1', 'deleted_at=1', 'missing_at=1', 'file_size=10', 'modified_at=10']:
    assert db.execute(store, params).rowcount == 1
    db.execute("INSERT INTO discovery_fts(rowid,words,labels) VALUES (1,'lighthouse','sea')")
    match = "SELECT rowid FROM discovery_fts WHERE discovery_fts MATCH 'light* sea*'"
    assert db.execute(match).fetchall() == [(1,)]
    db.execute('UPDATE media_items SET ' + change)
    assert not db.execute(match).fetchall()
    assert not db.execute(store, params).rowcount
    db.execute('UPDATE media_items SET hidden_at=NULL, deleted_at=NULL, missing_at=NULL, file_size=0, modified_at=NULL')
db.execute("INSERT INTO pending_rename VALUES (1,'/img/a','/img/b',x'01')")
try:
    db.execute('DELETE FROM media_items WHERE id=1')
except sqlite3.IntegrityError:
    pass
else:
    raise AssertionError('Pending rename lost')
db.execute('DELETE FROM pending_rename')
db.execute(store, params)
db.execute("INSERT INTO discovery_fts(rowid,words,labels) VALUES (1,'lighthouse','sea')")
db.execute('DELETE FROM media_items WHERE id=1')
assert not db.execute(match).fetchall()
assert not db.execute('PRAGMA foreign_key_check').fetchall()
for table in ['review_flags', 'recipe_versions']:
    assert not db.execute('SELECT * FROM ' + table).fetchall()
db.execute("INSERT INTO removed_items VALUES ('X','img/a',1,0)")
db.execute('DELETE FROM indexed_folders WHERE id=1')
assert not db.execute('SELECT * FROM removed_items').fetchall()
assert db.execute('PRAGMA integrity_check').fetchone() == ('ok',)
db.close()
print('SQLite: v1-v5 migration, prior data, upsert, uniqueness, constraints, cleanup, integrity OK')
