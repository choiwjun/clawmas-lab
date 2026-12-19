"""Tool calls of one OpenClaw session, from its stored records.

Usage: python3 -I toolcalls.py SESSION_ID OUT_TSV PATH...

PATH is a trajectory export folder, a JSON/JSONL file or an SQLite database.
Files and database rows count only when they mention SESSION_ID (an export
folder named for the turn counts whole). Prints tool<TAB>arguments rows in the
order found, without repeats, and writes them to OUT_TSV.
"""
import json
import os
import sqlite3
import sys

session, out, paths = sys.argv[1], sys.argv[2], sys.argv[3:]
ARG_KEYS = ("arguments", "input", "args")
CALL_TYPES = {"toolcall", "tool_call", "tool_use", "function_call", "toolinvocation"}
found = []


def args_of(o):
    for k in ARG_KEYS:
        if k in o:
            v = o[k]
            if isinstance(v, str):
                try:
                    v = json.loads(v)
                except ValueError:
                    pass
            return v
    return None


def walk(o):
    if isinstance(o, dict):
        name = o.get("name") or o.get("toolName") or o.get("tool")
        typ = str(o.get("type", "")).lower()
        a = args_of(o)
        is_def = "description" in o or "input_schema" in o or "parameters" in o
        if isinstance(name, str) and not is_def and (a is not None or typ in CALL_TYPES):
            row = (name, json.dumps(a, ensure_ascii=False, sort_keys=True)[:600])
            if row not in found:
                found.append(row)
        fn = o.get("function")
        if isinstance(fn, dict):
            walk(fn)
        for v in o.values():
            walk(v)
    elif isinstance(o, list):
        for v in o:
            walk(v)
    elif isinstance(o, str) and o[:1] in "[{":
        try:
            walk(json.loads(o))
        except ValueError:
            pass


def read_text(path, whole):
    try:
        txt = open(path, encoding="utf-8", errors="replace").read()
    except OSError:
        return
    if not whole and session not in txt:
        return
    try:
        walk(json.loads(txt))
        return
    except ValueError:
        pass
    for line in txt.splitlines():  # JSONL: only the session's lines unless whole
        if whole or session in line:
            try:
                walk(json.loads(line))
            except ValueError:
                continue


def read_db(path):
    try:
        con = sqlite3.connect("file:%s?mode=ro" % path, uri=True)
        tables = [r[0] for r in con.execute("select name from sqlite_master where type='table'")]
    except sqlite3.Error:
        return
    for t in tables:
        try:
            cur = con.execute('select * from "%s"' % t.replace('"', '""'))
        except sqlite3.Error:
            continue
        for row in cur:
            texts = [v.decode("utf-8", "replace") if isinstance(v, bytes) else v
                     for v in row if isinstance(v, (str, bytes))]
            if any(session in v for v in texts):
                for v in texts:
                    walk(v)
    con.close()


def is_db(path):
    try:
        with open(path, "rb") as f:
            return f.read(16) == b"SQLite format 3\x00"
    except OSError:
        return False


for p in paths:
    if os.path.isdir(p):
        for d, _, files in os.walk(p):
            for f in sorted(files):
                fp = os.path.join(d, f)
                read_db(fp) if is_db(fp) else read_text(fp, True)
    elif is_db(p):
        read_db(p)
    elif os.path.isfile(p):
        read_text(p, False)

with open(out, "w") as f:
    f.write("tool\targuments\n")
    for name, a in found:
        line = "%s\t%s\n" % (name, " ".join(a.split()))
        f.write(line)
        sys.stdout.write(line)
