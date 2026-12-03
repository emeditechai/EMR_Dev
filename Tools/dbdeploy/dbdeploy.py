#!/usr/bin/env python3
"""Deploys SQLScripts/ to a database named on the command line, and remembers what it ran.

    python3 Tools/dbdeploy/dbdeploy.py status   --db Nova_EMR [--from 2500]
    python3 Tools/dbdeploy/dbdeploy.py baseline --db Nova_EMR --upto 2599
    python3 Tools/dbdeploy/dbdeploy.py deploy   --db Nova_EMR [--dry-run] [--yes]
    python3 Tools/dbdeploy/dbdeploy.py run      --db Nova_EMR 2597 2599        (run named scripts again)
    python3 Tools/dbdeploy/dbdeploy.py repair   --db Nova_EMR [--from 2500]    (run scripts whose objects / menus are missing)

How it works
  * The database is always given with --db (nothing runs on a database by default). The server and login are those of
    ConnectionStrings:DefaultConnection in EMR.Web/appsettings.json (Tools/conn_string.py); --server / --user / --password
    override them (or DBDEPLOY_SERVER / DBDEPLOY_USER / DBDEPLOY_PASSWORD).
  * Each database keeps a journal, dbo.DbScriptJournal: the scripts run on it (file name, SHA-256, when, by whom, how
    long). "deploy" runs, in number order, every script that is not in the journal and stops at the first error.
  * A database that already has the scripts (every database before this tool) is first given a baseline: "baseline
    --upto N" writes the scripts up to N into the journal without running them. "status" helps to choose N: it checks
    each script's tables, procedures, functions, columns, menus and pages on the database ("missing" column).
  * Scripts always run with sqlcmd -I (QUOTED_IDENTIFIER ON) and -b (stop on error). Without -I the menu / page /
    control batches fail on the tables with filtered indexes (Msg 1934) while the procedures go in - the menus that
    were missing on sit_EMR and Nova_EMR on 2026-12-03.
  * Scripts for the licence database (CENTRAL_LIC_DB in the name) are left out unless --central is given.
  * Only numbered files (NNNN_name.sql) are scripts; temp_* / fix_* and other files are ignored.
"""
import argparse
import datetime
import getpass
import glob
import hashlib
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SCRIPTS = os.path.join(ROOT, "SQLScripts")
sys.path.insert(0, os.path.join(ROOT, "Tools"))

JOURNAL_DDL = """
IF OBJECT_ID('dbo.DbScriptJournal', 'U') IS NULL
    CREATE TABLE dbo.DbScriptJournal (
        ScriptName  NVARCHAR(260) NOT NULL CONSTRAINT PK_DbScriptJournal PRIMARY KEY,
        ScriptNo    INT           NOT NULL,
        Checksum    CHAR(64)      NOT NULL,
        Kind        VARCHAR(10)   NOT NULL,          -- RUN | BASELINE
        AppliedOn   DATETIME      NOT NULL CONSTRAINT DF_DbScriptJournal_AppliedOn DEFAULT GETDATE(),
        AppliedBy   NVARCHAR(128) NOT NULL,
        DurationMs  INT           NULL
    );
"""


# ── connection ─────────────────────────────────────────────────────────────────────────────────────────────────
def connection(args):
    from conn_string import default_connection
    cs = dict(p.split("=", 1) for p in default_connection().split(";") if "=" in p)
    k = {a.lower().replace(" ", ""): v for a, v in cs.items()}
    server = args.server or os.environ.get("DBDEPLOY_SERVER") or k.get("server") or k.get("datasource")
    user = args.user or os.environ.get("DBDEPLOY_USER") or k.get("userid") or k.get("uid")
    password = args.password or os.environ.get("DBDEPLOY_PASSWORD") or k.get("password") or k.get("pwd")
    return server, user, password


def connect(args):
    import pymssql
    server, user, password = connection(args)
    srv = server.replace("tcp:", "")
    host, port = (srv.split(",") + ["1433"])[:2]
    return pymssql.connect(server=host, port=int(port), user=user, password=password, database=args.db, autocommit=True)


def sqlcmd(args, path):
    server, user, password = connection(args)
    cmd = ["sqlcmd", "-S", server, "-d", args.db, "-U", user, "-P", password, "-C", "-b", "-I", "-i", path]
    return subprocess.run(cmd, capture_output=True, text=True)


# ── scripts ────────────────────────────────────────────────────────────────────────────────────────────────────
def scripts(args):
    out = []
    for path in glob.glob(os.path.join(SCRIPTS, "*.sql")):
        name = os.path.basename(path)
        m = re.match(r"^(\d+)_", name)
        if not m:
            continue
        if "CENTRAL_LIC_DB" in name.upper() and not args.central:
            continue
        out.append((int(m.group(1)), name, path))
    out.sort(key=lambda s: (s[0], s[1].lower()))
    return out


def checksum(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def journal(con, create=True):
    cur = con.cursor()
    if create:
        cur.execute(JOURNAL_DDL)
    else:
        cur.execute("SELECT OBJECT_ID('dbo.DbScriptJournal', 'U')")
        if cur.fetchone()[0] is None:
            return {}                     # status only reads: the journal is created by baseline / deploy / run / repair
    cur.execute("SELECT ScriptName, Checksum, Kind, AppliedOn FROM dbo.DbScriptJournal")
    return {r[0]: r for r in cur.fetchall()}


def record(con, no, name, path, kind, ms=None):
    cur = con.cursor()
    cur.execute("""MERGE dbo.DbScriptJournal AS t USING (SELECT %s AS ScriptName) s ON t.ScriptName = s.ScriptName
                   WHEN MATCHED THEN UPDATE SET Checksum = %s, Kind = %s, AppliedOn = GETDATE(), AppliedBy = %s, DurationMs = %s
                   WHEN NOT MATCHED THEN INSERT (ScriptName, ScriptNo, Checksum, Kind, AppliedBy, DurationMs) VALUES (%s, %s, %s, %s, %s, %s);""",
                (name, checksum(path), kind, getpass.getuser(), ms, name, no, checksum(path), kind, getpass.getuser(), ms))


# ── what a script creates, and whether the database has it ────────────────────────────────────────────────────
RX_OBJ = re.compile(r"CREATE\s+(?:OR\s+ALTER\s+)?(?:TABLE|PROC(?:EDURE)?|FUNCTION|VIEW|TRIGGER)\s+((?:\[?\w+\]?\.)?\[?#?\w+\]?)", re.I)
RX_COL = re.compile(r"COL_LENGTH\(\s*N?'([\w\.\[\]]+)'\s*,\s*N?'(\w+)'\s*\)\s*IS\s+NULL", re.I)
RX_PAGE = re.compile(r"@(?:Page_Code|PageCode)\s*=\s*N?'([\w\.]+)'", re.I)
RX_MENU = re.compile(r"@(?:Menu_Code|MenuCode)\s*=\s*N?'([\w\.]+)'", re.I)


def catalogue(con):
    cur = con.cursor()
    cur.execute("SELECT LOWER(s.name + '.' + o.name) FROM sys.objects o JOIN sys.schemas s ON s.schema_id = o.schema_id "
                "WHERE o.type IN ('U','P','FN','IF','TF','V','TR')")
    objs = {r[0] for r in cur.fetchall()}
    cur.execute("SELECT LOWER(s.name + '.' + t.name + '.' + c.name) FROM sys.columns c JOIN sys.tables t ON t.object_id = c.object_id "
                "JOIN sys.schemas s ON s.schema_id = t.schema_id")
    cols = {r[0] for r in cur.fetchall()}
    pages, menus = set(), set()
    if "dbo.pagemaster" in objs:
        cur.execute("SELECT UPPER(Page_Code) FROM dbo.PageMaster"); pages = {r[0] for r in cur.fetchall()}
    if "dbo.menumaster" in objs:
        cur.execute("SELECT UPPER(Menu_Code) FROM dbo.MenuMaster"); menus = {r[0] for r in cur.fetchall()}
    return objs, cols, pages, menus


def missing(path, cat):
    objs, cols, pages, menus = cat
    nm = lambda x: (lambda y: y if "." in y else "dbo." + y)(x.replace("[", "").replace("]", "").strip().lower())
    with open(path, encoding="utf-8", errors="ignore") as f:
        text = re.sub(r"--[^\n]*", "", f.read())
    # a script that drops what it creates (a temporary helper) is not checked for it
    dropped = {nm(d) for d in re.findall(r"DROP\s+(?:PROC(?:EDURE)?|FUNCTION|TABLE|VIEW)\s+(?:IF\s+EXISTS\s+)?((?:\[?\w+\]?\.)?\[?\w+\]?)", text, re.I)}
    miss = []
    for o in sorted({nm(m) for m in RX_OBJ.findall(text)}):
        if "#" in o or o in dropped or o.endswith(".dbo"):
            continue
        if o not in objs:
            miss.append("object " + o)
    for tb, c in sorted(set(RX_COL.findall(text))):
        if nm(tb) + "." + c.lower() not in cols:
            miss.append("column " + nm(tb) + "." + c)
    if pages or menus:
        for p in sorted(set(RX_PAGE.findall(text))):
            if p.upper() not in pages:
                miss.append("page " + p)
        for m in sorted(set(RX_MENU.findall(text))):
            if m.upper() not in menus and m.upper() not in pages:
                miss.append("menu " + m)
    return miss


# ── commands ───────────────────────────────────────────────────────────────────────────────────────────────────
def header(args, con):
    server, _, _ = connection(args)
    cur = con.cursor(); cur.execute("SELECT DB_NAME(), @@SERVERNAME"); db, srv = cur.fetchone()
    print(f"Server {srv} ({server}) · database {db}")


def cmd_status(args):
    con = connect(args); header(args, con)
    j, cat = journal(con, create=False), catalogue(con)
    rows = [s for s in scripts(args) if s[0] >= args.start]
    pending = changed = flagged = 0
    for no, name, path in rows:
        jr = j.get(name)
        state = "-" if not jr else (jr[2].lower() + (" CHANGED" if jr[1] != checksum(path) else ""))
        miss = missing(path, cat)
        pending += not jr; changed += bool(jr and jr[1] != checksum(path)); flagged += bool(miss)
        if args.all or not jr or miss or "CHANGED" in state:
            print(f"{name:<70} {state:<16} {'; '.join(miss[:4]) + (' ...' if len(miss) > 4 else '') if miss else ''}")
    print(f"\n{len(rows)} scripts from {args.start}: {pending} not in the journal, {changed} changed since run, {flagged} with something missing.")
    if not j:
        print("The journal is empty: give the database a baseline first (baseline --upto N).")


def cmd_baseline(args):
    con = connect(args); header(args, con)
    j = journal(con, create=not args.dry_run)
    todo = [s for s in scripts(args) if s[0] <= args.upto and s[1] not in j]
    print(f"{len(todo)} scripts up to {args.upto} go into the journal as BASELINE (not run).")
    if args.dry_run or not confirm(args):
        return
    for no, name, path in todo:
        record(con, no, name, path, "BASELINE")
    print("Done.")


def run_scripts(args, con, todo):
    for no, name, path in todo:
        print(f"→ {name} ... ", end="", flush=True)
        if args.dry_run:
            print("(dry run)"); continue
        t = time.time()
        r = sqlcmd(args, path)
        ms = int((time.time() - t) * 1000)
        if r.returncode != 0:
            print("FAILED")
            print((r.stdout + r.stderr).strip()[-3000:])
            print(f"\nStopped at {name}: nothing after it was run. Fix it and run deploy again.")
            return False
        record(con, no, name, path, "RUN", ms)
        last = [l for l in r.stdout.splitlines() if l.strip() and "rows affected" not in l]
        print(f"ok ({ms} ms){'  ' + last[-1].strip()[:100] if last else ''}")
    return True


def cmd_deploy(args):
    con = connect(args); header(args, con)
    j = journal(con, create=not args.dry_run)
    if not j:
        print("The journal of this database is empty: give it a baseline first (status, then baseline --upto N).")
        return
    todo = [s for s in scripts(args) if s[1] not in j and s[0] >= args.start]
    if not todo:
        print("Nothing to deploy: every script is in the journal."); return
    print(f"{len(todo)} script(s) to run:"); [print("   " + s[1]) for s in todo]
    if args.dry_run or confirm(args):
        run_scripts(args, con, todo)


def cmd_run(args):
    con = connect(args); header(args, con); journal(con, create=not args.dry_run)
    want = {int(n) for n in args.numbers}
    todo = [s for s in scripts(args) if s[0] in want]
    if not todo:
        print("No script with those numbers."); return
    print("Run again:"); [print("   " + s[1]) for s in todo]
    if args.dry_run or confirm(args):
        run_scripts(args, con, todo)


def cmd_repair(args):
    con = connect(args); header(args, con); journal(con, create=not args.dry_run)
    cat = catalogue(con)
    todo = [s for s in scripts(args) if s[0] >= args.start and missing(s[2], cat)]
    if not todo:
        print("Nothing missing."); return
    print("Scripts whose objects / menus are missing (they run again - check they are safe to run twice):")
    for s in todo:
        print(f"   {s[1]}: {'; '.join(missing(s[2], cat)[:4])}")
    if args.dry_run or confirm(args):
        run_scripts(args, con, todo)


def confirm(args):
    if args.yes or args.dry_run:
        return True
    return input(f"Type the database name ({args.db}) to go on: ").strip() == args.db


def main():
    p = argparse.ArgumentParser(description="Deploy SQLScripts to a database (see the top of this file).")
    sub = p.add_subparsers(dest="cmd", required=True)
    for name in ("status", "baseline", "deploy", "run", "repair"):
        s = sub.add_parser(name)
        s.add_argument("--db", required=True, help="database name, e.g. Dev_EMR / sit_EMR / Nova_EMR")
        s.add_argument("--server"); s.add_argument("--user"); s.add_argument("--password")
        s.add_argument("--central", action="store_true", help="include the CENTRAL_LIC_DB scripts")
        s.add_argument("--yes", action="store_true", help="do not ask for confirmation")
        s.add_argument("--dry-run", action="store_true")
        if name in ("status", "deploy", "repair"):
            s.add_argument("--from", dest="start", type=int, default=0, help="only scripts from this number")
        if name == "status":
            s.add_argument("--all", action="store_true", help="list every script, not only those needing attention")
        if name == "baseline":
            s.add_argument("--upto", type=int, required=True)
        if name == "run":
            s.add_argument("numbers", nargs="+")
    args = p.parse_args()
    {"status": cmd_status, "baseline": cmd_baseline, "deploy": cmd_deploy, "run": cmd_run, "repair": cmd_repair}[args.cmd](args)


if __name__ == "__main__":
    main()
