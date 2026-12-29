"""Build a local, read-only lookup table without modifying the source dictionary."""
import pathlib
import sqlite3
import sys

source, output = map(pathlib.Path, sys.argv[1:])
with sqlite3.connect(output) as db:
    db.execute("DROP TABLE IF EXISTS terms")
    db.execute("CREATE TABLE terms(key TEXT PRIMARY KEY, words TEXT) WITHOUT ROWID")
    with source.open(encoding="euc_jp") as lines:
        for line in lines:
            if line.startswith(";"):
                continue
            key, sep, body = line.rstrip().partition(" /")
            if not sep or not key or not "ぁ" <= key[0] <= "ん":
                continue
            options = []
            for item in body.split("/"):
                word = item.partition(";")[0]
                if word and not word.startswith(("(", "[")) and not word.endswith("]"):
                    options.append(word)
            if options:
                db.execute("INSERT OR REPLACE INTO terms VALUES (?,?)", (key, "/".join(options)))
