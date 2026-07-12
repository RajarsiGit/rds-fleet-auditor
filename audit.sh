#!/usr/bin/env bash
# rds-fleet-auditor: loops over RDS instances across regions and flags ones missing recent
# snapshots, running a disallowed instance class, or missing required tags.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# shellcheck source=config/config.sh
source "$SCRIPT_DIR/config/config.sh"
# shellcheck source=lib/checks.sh
source "$SCRIPT_DIR/lib/checks.sh"
# shellcheck source=lib/report.sh
source "$SCRIPT_DIR/lib/report.sh"

PROFILE=""
REGIONS_OVERRIDE=""

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --profile <name>          AWS CLI profile to use (default: default profile / env credentials)
  --regions <r1,r2,...>     Comma-separated regions to audit (default: all enabled regions)
  --snapshot-max-age <days> Override SNAPSHOT_MAX_AGE_DAYS from config/config.sh
  --output-dir <path>       Override OUTPUT_DIR from config/config.sh
  -h, --help                Show this help text

Exit codes:
  0  no compliance issues found
  1  one or more instances flagged
  2  usage or preflight error (missing deps, bad credentials, bad config)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --profile)
            PROFILE="$2"; shift 2 ;;
        --regions)
            REGIONS_OVERRIDE="$2"; shift 2 ;;
        --snapshot-max-age)
            SNAPSHOT_MAX_AGE_DAYS="$2"; shift 2 ;;
        --output-dir)
            OUTPUT_DIR="$2"; shift 2 ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 2 ;;
    esac
done

AWS_ARGS=()
[[ -n "$PROFILE" ]] && AWS_ARGS+=(--profile "$PROFILE")

# --- Preflight ---
command -v aws >/dev/null 2>&1 || { echo "error: aws CLI not found on PATH" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "error: jq not found on PATH" >&2; exit 2; }

if ! aws sts get-caller-identity "${AWS_ARGS[@]}" >/dev/null 2>&1; then
    echo "error: unable to validate AWS credentials (check --profile / env vars)" >&2
    exit 2
fi

load_checks_config

# --- Region discovery ---
if [[ -n "$REGIONS_OVERRIDE" ]]; then
    IFS=',' read -r -a REGIONS <<< "$REGIONS_OVERRIDE"
else
    mapfile -t REGIONS < <(aws ec2 describe-regions "${AWS_ARGS[@]}" \
        --query 'Regions[].RegionName' --output text | tr '\t' '\n')
fi

if [[ "${#REGIONS[@]}" -eq 0 ]]; then
    echo "error: no regions to audit" >&2
    exit 2
fi

report_init "$OUTPUT_DIR"

echo "Auditing ${#REGIONS[@]} region(s): ${REGIONS[*]}"

for region in "${REGIONS[@]}"; do
    instances_json=$(aws rds describe-db-instances "${AWS_ARGS[@]}" --region "$region" --output json 2>/dev/null) \
        || { echo "warn: skipping region $region (describe-db-instances failed)" >&2; continue; }

    instance_count=$(jq '.DBInstances | length' <<<"$instances_json")
    [[ "$instance_count" -eq 0 ]] && continue

    while IFS= read -r instance; do
        id=$(jq -r '.DBInstanceIdentifier' <<<"$instance")
        class=$(jq -r '.DBInstanceClass' <<<"$instance")
        engine=$(jq -r '.Engine' <<<"$instance")
        tags_json=$(jq -c '.TagList' <<<"$instance")

        issues=()

        class_flag="OK"
        if ! is_class_allowed "$class"; then
            class_flag="WRONG_INSTANCE_CLASS"
            issues+=("WRONG_INSTANCE_CLASS")
        fi

        missing_tags=$(missing_tags_for_instance "$tags_json")
        [[ -n "$missing_tags" ]] && issues+=("MISSING_TAGS:${missing_tags}")

        get_snapshot_status "$region" "$id"
        if [[ -z "$SNAPSHOT_LAST_DATE" ]]; then
            issues+=("NO_SNAPSHOT")
        elif [[ "$SNAPSHOT_AGE_DAYS" -gt "$SNAPSHOT_MAX_AGE_DAYS" ]]; then
            issues+=("STALE_SNAPSHOT(${SNAPSHOT_AGE_DAYS}d)")
        fi

        if [[ "${#issues[@]}" -eq 0 ]]; then
            status="OK"
        else
            status=$(IFS=';'; echo "${issues[*]}")
        fi

        report_add_row "$region" "$id" "$engine" "$class" \
            "$SNAPSHOT_LAST_DATE" "$SNAPSHOT_AGE_DAYS" "$missing_tags" "$class_flag" "$status"
    done < <(jq -c '.DBInstances[]' <<<"$instances_json")
done

report_print_summary

if [[ "$TOTAL_FLAGGED" -gt 0 ]]; then
    exit 1
fi
exit 0
