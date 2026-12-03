# dbdeploy — run SQLScripts on a database you name

`Tools/dbdeploy/dbdeploy.py` deploys the numbered scripts in `SQLScripts/` (`NNNN_name.sql`) to the database given
with `--db`, in number order, and keeps a journal of what ran in that database (`dbo.DbScriptJournal`).
Server and login come from `ConnectionStrings:DefaultConnection` (EMR.Web/appsettings.json); `--server`, `--user`,
`--password` (or `DBDEPLOY_SERVER` / `DBDEPLOY_USER` / `DBDEPLOY_PASSWORD`) point it elsewhere.

Needs: `sqlcmd`, Python 3 with `pymssql` (and `cryptography` when the connection string is `ENC:`).

| Command | What it does |
|---|---|
| `status --db X [--from N] [--all]` | Read only. Per script: in the journal or not, changed since it ran, and what it creates that the database does not have (tables, procedures, functions, columns, menus, pages). |
| `baseline --db X --upto N` | Writes the scripts up to N into the journal **without running them** — once, for a database that already had the scripts before this tool. |
| `deploy --db X [--dry-run]` | Runs every script not in the journal, in order; stops at the first error. |
| `run --db X 2597 2599` | Runs the named scripts again (and journals them). |
| `repair --db X [--from N]` | Runs again the scripts whose objects / menus / pages are missing (check they are safe to run twice). |

Every command that writes asks you to type the database name (or `--yes`). `--dry-run` changes nothing.
Scripts for the licence database (`CENTRAL_LIC_DB` in the name) are skipped unless `--central`.

## First time on an existing database

```bash
python3 Tools/dbdeploy/dbdeploy.py status   --db Nova_EMR --from 2500    # what is missing?
python3 Tools/dbdeploy/dbdeploy.py baseline --db Nova_EMR --upto 2599    # the scripts it already has
python3 Tools/dbdeploy/dbdeploy.py deploy   --db Nova_EMR                # from now on: only the new ones
```

## Why sqlcmd -I

Scripts always run with `sqlcmd -I -b` (QUOTED_IDENTIFIER ON, stop on error). Without `-I` the batches that write the
menu / pages / controls fail on tables with filtered indexes (Msg 1934) while the procedures still go in — which is how
sit_EMR and Nova_EMR ended up without the new menus on 2026-12-03. Whatever runs the scripts by hand (SSMS, sqlcmd)
must have QUOTED_IDENTIFIER ON.
