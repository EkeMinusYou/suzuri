"""Build a local, read-only lookup table without modifying the source dictionary."""
import pathlib
import sqlite3
import sys

source, output = map(pathlib.Path, sys.argv[1:])
with sqlite3.connect(output) as db:
    db.execute("BEGIN")
    db.execute("DROP TABLE IF EXISTS annotations")
    db.execute(
        "CREATE TABLE annotations(key TEXT, word TEXT, note TEXT NOT NULL, "
        "PRIMARY KEY(key, word)) WITHOUT ROWID"
    )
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
                word, _, note = item.partition(";")
                if word and not word.startswith(("(", "[")) and not word.endswith("]"):
                    options.append(word)
                    if note.strip():
                        db.execute(
                            "INSERT OR REPLACE INTO annotations VALUES (?,?,?)",
                            (key, word, note.strip()),
                        )
            if options:
                db.execute("INSERT OR REPLACE INTO terms VALUES (?,?)", (key, "/".join(options)))
