# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A shell-scripted, read-only RDS compliance auditor. It loops over AWS regions, pulls every RDS
instance via the AWS CLI, and flags instances that lack a recent snapshot, run a disallowed
instance class, or are missing required tags. No build step, no package manager, no tests
directory — this is a pure bash + `aws` CLI + `jq` tool.

## Commands

```sh
./audit.sh                                       # audit all enabled regions, default AWS profile
./audit.sh --profile myprofile
./audit.sh --regions us-east-1,us-west-2 --snapshot-max-age 14
./audit.sh --output-dir /var/log/rds-audit
./audit.sh --help

bash -n audit.sh lib/checks.sh lib/report.sh config/config.sh   # syntax-check (shellcheck not always available)
```

There is no automated test suite. To exercise `lib/checks.sh`/`lib/report.sh` logic without
hitting real AWS, put a stub `aws` executable earlier on `PATH` that returns canned JSON for
`sts get-caller-identity`, `ec2 describe-regions`, `rds describe-db-instances`, and
`rds describe-db-snapshots`, then run `PATH="/path/to/stub-bin:$PATH" ./audit.sh`. See the
"Testing without real AWS access" section of README.md.

Requires `aws` CLI v2 and `jq` on PATH, and bash 4+ (uses `mapfile` and nameref `local -n` args).
GNU `date -d` is required for date-arithmetic in the snapshot-age check — this works out of the
box on Linux/Git Bash but needs GNU coreutils on macOS (BSD `date` doesn't support `-d`).

## Architecture

Three-layer flow, all sourced into a single bash process (`audit.sh` sources
`config/config.sh`, `lib/checks.sh`, `lib/report.sh` — there's no subshell isolation, so
functions and globals from all three are visible in `audit.sh`'s scope):

1. **`config/config.sh` + `config/*.txt`** — all policy (snapshot-age threshold, output dir,
   allowed instance-class glob patterns, required tag keys) lives here, not in code. CLI flags
   in `audit.sh` (`--snapshot-max-age`, `--output-dir`) override the config.sh defaults at
   runtime.

2. **`lib/checks.sh`** — pure check functions, no I/O side effects beyond AWS calls:
   - `load_checks_config()` reads the two `.txt` list files into the `ALLOWED_CLASSES` and
     `REQUIRED_TAGS` globals (comment/blank-line stripping via `load_list_file`).
   - `is_class_allowed(class)` — bash glob match against `ALLOWED_CLASSES`.
   - `missing_tags_for_instance(tags_json)` — jq-extracts tag keys from an instance's `TagList`
     JSON, diffs against `REQUIRED_TAGS`.
   - `get_snapshot_status(region, instance_id)` — calls `describe-db-snapshots`, sets the
     `SNAPSHOT_LAST_DATE`/`SNAPSHOT_AGE_DAYS` globals (not return values — caller reads globals
     immediately after calling). Empty `SNAPSHOT_LAST_DATE` means no snapshots exist at all.

3. **`lib/report.sh`** — the single choke point for output. `report_add_row(...)` is called once
   per instance and does three things: writes a CSV row to `REPORT_FILE` (with `csv_quote` for
   fields containing commas, e.g. multi-tag `MissingTags`), increments the running counters
   (`TOTAL_INSTANCES`, `TOTAL_FLAGGED`, per-issue-type counts), and appends a formatted line to
   `FLAGGED_LINES` for the console table. `report_print_summary()` prints everything at the end.
   Every instance gets a CSV row whether compliant or not, so the report is also a full fleet
   inventory snapshot, not just a flag list.

`audit.sh` itself: arg parsing → preflight (`aws`/`jq` on PATH, `sts get-caller-identity`) →
region discovery (`ec2 describe-regions`, or `--regions` override) → per-region
`describe-db-instances` (which conveniently returns `TagList` inline, avoiding a
per-instance `list-tags-for-resource` call) → per-instance loop running all three checks and
calling `report_add_row`. A region where `describe-db-instances` fails (e.g. no access) is
logged to stderr and skipped rather than aborting the run. Exit code is `0` clean / `1` flagged /
`2` usage-or-preflight error — designed to be cron/CI-friendly.

## Known scope limits (see README for detail)

- Aurora snapshots are cluster-level, not instance-level; this tool only checks
  `describe-db-snapshots` per instance, so Aurora members will misreport as `NO_SNAPSHOT`.
- Single AWS account/profile per run — no built-in multi-account looping.
- Tag *presence* is checked, not tag values.
