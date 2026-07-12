# rds-fleet-auditor

A shell-scripted RDS compliance auditor. It loops over every enabled region in an AWS account
(or a region list you specify), pulls every RDS instance, and flags any that:

- have **no snapshot within the last N days** (`STALE_SNAPSHOT`), or no snapshot at all
  (`NO_SNAPSHOT`)
- run an **instance class outside your approved allowlist** (`WRONG_INSTANCE_CLASS`)
- are **missing one or more required tags** (`MISSING_TAGS`)

It's built to be run ad hoc from a terminal or on a schedule (cron, a CI job, etc.) — a non-zero
exit code means something was flagged, which you can wire into alerting.

## How it works

```
audit.sh
  ├─ preflight: checks aws/jq are on PATH, validates credentials
  ├─ config/config.sh          → thresholds, file paths, output dir
  ├─ lib/checks.sh             → loads allowlist/required-tags, runs the three checks
  ├─ region discovery          → aws ec2 describe-regions (or --regions override)
  └─ per region:
       aws rds describe-db-instances --region <r> --output json
       for each instance:
         is_class_allowed()          → checks DBInstanceClass against config/allowed-instance-classes.txt
         missing_tags_for_instance() → diffs TagList against config/required-tags.txt
         get_snapshot_status()       → aws rds describe-db-snapshots, computes age in days
         lib/report.sh: report_add_row() → writes one CSV row + updates running counters
  └─ report_print_summary()     → console totals + table of flagged instances
```

Every instance produces exactly one row in the CSV, whether it's compliant or not — so the
report doubles as a point-in-time inventory snapshot of the whole fleet, not just a list of
problems.

`TagList` comes back embedded in the `describe-db-instances` response, so the tag check doesn't
cost an extra API call per instance. The snapshot check does need one `describe-db-snapshots`
call per instance, since RDS doesn't expose "most recent snapshot" on the instance itself.

## Requirements

- **AWS CLI v2**, configured with credentials (a named profile, or env vars / instance role)
- **jq** (`winget install jqlang.jq`, `brew install jq`, `apt install jq`, ...)
- **bash 4+** (uses `mapfile` and nameref (`local -n`) function args — on macOS, the stock
  `/bin/bash` is 3.2, so use a Homebrew bash or run in Git Bash/WSL/Linux)
- **GNU date** (`date -u -d "..."`) — ships with Git Bash and Linux; macOS's BSD `date` does
  **not** support `-d` the same way, so on macOS install GNU coreutils (`brew install coreutils`)
  and either alias `date` to `gdate` or adjust `lib/checks.sh`

### Minimum IAM permissions

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "rds:DescribeDBInstances",
        "rds:DescribeDBSnapshots",
        "ec2:DescribeRegions",
        "sts:GetCallerIdentity"
      ],
      "Resource": "*"
    }
  ]
}
```

This is read-only — the script never calls a mutating RDS/EC2 API.

## Usage

```sh
./audit.sh                                       # all enabled regions, default profile
./audit.sh --profile myprofile
./audit.sh --regions us-east-1,us-west-2 --snapshot-max-age 14
./audit.sh --output-dir /var/log/rds-audit
./audit.sh --help
```

| Flag                          | Description                                                  | Default                      |
|--------------------------------|----------------------------------------------------------------|--------------------------------|
| `--profile <name>`             | AWS CLI profile to use                                         | default profile / env creds    |
| `--regions <r1,r2,...>`        | Comma-separated regions to audit, skips auto-discovery         | all enabled regions            |
| `--snapshot-max-age <days>`    | Max snapshot age (days) before flagging `STALE_SNAPSHOT`       | `7` (from `config/config.sh`)  |
| `--output-dir <path>`          | Where the CSV report is written                                | `reports/`                     |
| `-h`, `--help`                 | Show usage and exit                                             | —                               |

### Exit codes

| Code | Meaning                                                        |
|------|------------------------------------------------------------------|
| `0`  | Ran cleanly, no instances flagged                                 |
| `1`  | Ran cleanly, one or more instances flagged                        |
| `2`  | Usage error or preflight failure (missing `aws`/`jq`, bad credentials, missing config file) |

Regions where `describe-db-instances` fails outright (e.g. disabled/opt-in regions without
access) are logged as a warning to stderr and skipped, rather than aborting the whole run.

## Configuration

All policy lives in `config/`, not in the script — edit these files, no code changes needed:

- **`config/config.sh`** — `SNAPSHOT_MAX_AGE_DAYS` and `OUTPUT_DIR` defaults, plus the paths to
  the two list files below. CLI flags override these at runtime.
- **`config/allowed-instance-classes.txt`** — one glob pattern per line, e.g. `db.r6g.*` or
  `db.t3.medium`. Blank lines and `#` comments are ignored. Any `DBInstanceClass` that doesn't
  match at least one pattern is flagged `WRONG_INSTANCE_CLASS`.
- **`config/required-tags.txt`** — one required tag *key* per line (values aren't checked, only
  presence). Any instance missing one or more of these keys is flagged
  `MISSING_TAGS:<comma-separated-missing-keys>`.

## Output

**Console** — a summary of instances scanned/flagged broken down by issue type, followed by a
table of only the flagged instances:

```
=== RDS Fleet Audit Summary ===
Instances scanned : 5
Instances flagged : 4
  NO_SNAPSHOT          : 1
  STALE_SNAPSHOT       : 1
  WRONG_INSTANCE_CLASS : 1
  MISSING_TAGS         : 1

REGION         DB_INSTANCE_ID               ENGINE     CLASS            ISSUES
us-east-1      db-wrongclass                mysql      db.m3.xlarge     WRONG_INSTANCE_CLASS
us-east-1      db-missingtags               mysql      db.t3.medium     MISSING_TAGS:Owner,CostCenter
us-east-1      db-nosnapshot                postgres   db.t3.small      NO_SNAPSHOT
us-east-1      db-stale                     postgres   db.t4g.micro     STALE_SNAPSHOT(30d)

Full report written to: reports/rds-audit-20260712T174228Z.csv
```

**CSV** — `reports/rds-audit-<UTC-timestamp>.csv`, one row per instance (compliant or not):

`Region, DBInstanceIdentifier, Engine, InstanceClass, LastSnapshotDate, SnapshotAgeDays, MissingTags, ClassFlag, Status`

`Status` holds `OK` or a `;`-joined list of issue codes (e.g. `WRONG_INSTANCE_CLASS;NO_SNAPSHOT`).
Fields containing commas (like a multi-tag `MissingTags` value) are quoted per standard CSV
escaping, so the file opens cleanly in Excel/Sheets or any CSV-aware tool. CSV files are
gitignored (`reports/*.csv`) — only `reports/.gitkeep` is tracked, so the directory exists in a
fresh checkout.

## Known v1 limitations

- **Aurora**: Aurora snapshots are cluster-level (`describe-db-cluster-snapshots`), not
  instance-level. This tool checks `describe-db-snapshots` per instance, so Aurora cluster
  members will likely show up as `NO_SNAPSHOT` even when the cluster itself has recent backups.
  Treat Aurora results with that caveat, or extend `lib/checks.sh` to special-case
  `DBClusterIdentifier`.
- **Single account/profile per run** — no built-in loop over multiple profiles/accounts. For a
  multi-account fleet, wrap `audit.sh` in an outer loop over profiles (each run already writes a
  timestamped, non-clobbering CSV).
- **Tag values aren't validated**, only key presence — e.g. `Environment=""` still counts as
  present.

## Project layout

```
rds-fleet-auditor/
├── audit.sh                            # entrypoint: arg parsing, orchestration
├── lib/
│   ├── checks.sh                       # is_class_allowed, missing_tags_for_instance, get_snapshot_status
│   └── report.sh                       # CSV writer + console summary
├── config/
│   ├── config.sh                       # defaults (thresholds, paths)
│   ├── allowed-instance-classes.txt    # editable allowlist
│   └── required-tags.txt               # editable required-tag list
└── reports/                            # generated CSVs land here (gitignored)
```

## Extending

- **New check**: add a function to `lib/checks.sh`, call it from the per-instance loop in
  `audit.sh`, append its issue code to the `issues` array, and add a corresponding CSV column in
  `lib/report.sh` if it needs its own field (or just fold it into `Status`).
- **Different output** (Slack/SNS/JSON): `report_add_row` is the single choke point where every
  instance's result is known — that's the place to add a second sink alongside the CSV write.

## Testing without real AWS access

There's no test suite checked in, but the check logic (`lib/checks.sh`) and reporting
(`lib/report.sh`) can be exercised without hitting AWS by putting a stub `aws` script earlier on
`PATH` that returns canned JSON for `sts get-caller-identity`, `ec2 describe-regions`,
`rds describe-db-instances`, and `rds describe-db-snapshots`, then running:

```sh
PATH="/path/to/stub-bin:$PATH" ./audit.sh --output-dir /tmp/rds-audit-test
```
