#!/usr/bin/env bash
# Console summary + CSV report writer.

REPORT_FILE=""
TOTAL_INSTANCES=0
TOTAL_FLAGGED=0
COUNT_NO_SNAPSHOT=0
COUNT_STALE_SNAPSHOT=0
COUNT_WRONG_CLASS=0
COUNT_MISSING_TAGS=0
FLAGGED_LINES=()

CSV_HEADER="Region,DBInstanceIdentifier,Engine,InstanceClass,LastSnapshotDate,SnapshotAgeDays,MissingTags,ClassFlag,Status"

# Quotes a CSV field if it contains a comma, double quote, or newline.
csv_quote() {
    local field="$1"
    if [[ "$field" == *,* || "$field" == *\"* || "$field" == *$'\n'* ]]; then
        field="${field//\"/\"\"}"
        printf '"%s"' "$field"
    else
        printf '%s' "$field"
    fi
}

report_init() {
    local output_dir="$1"
    mkdir -p "$output_dir"
    local timestamp
    timestamp=$(date -u +%Y%m%dT%H%M%SZ)
    REPORT_FILE="${output_dir%/}/rds-audit-${timestamp}.csv"
    echo "$CSV_HEADER" > "$REPORT_FILE"
}

# Args: region id engine class last_snapshot_date age_days missing_tags class_flag status
report_add_row() {
    local region="$1" id="$2" engine="$3" class="$4" last_date="$5"
    local age_days="$6" missing_tags="$7" class_flag="$8" status="$9"

    {
        csv_quote "$region"; printf ','
        csv_quote "$id"; printf ','
        csv_quote "$engine"; printf ','
        csv_quote "$class"; printf ','
        csv_quote "$last_date"; printf ','
        csv_quote "$age_days"; printf ','
        csv_quote "$missing_tags"; printf ','
        csv_quote "$class_flag"; printf ','
        csv_quote "$status"; printf '\n'
    } >> "$REPORT_FILE"

    TOTAL_INSTANCES=$((TOTAL_INSTANCES + 1))

    if [[ "$status" != "OK" ]]; then
        TOTAL_FLAGGED=$((TOTAL_FLAGGED + 1))
        [[ "$status" == *NO_SNAPSHOT* ]] && COUNT_NO_SNAPSHOT=$((COUNT_NO_SNAPSHOT + 1))
        [[ "$status" == *STALE_SNAPSHOT* ]] && COUNT_STALE_SNAPSHOT=$((COUNT_STALE_SNAPSHOT + 1))
        [[ "$status" == *WRONG_INSTANCE_CLASS* ]] && COUNT_WRONG_CLASS=$((COUNT_WRONG_CLASS + 1))
        [[ "$status" == *MISSING_TAGS* ]] && COUNT_MISSING_TAGS=$((COUNT_MISSING_TAGS + 1))
        FLAGGED_LINES+=("$(printf '%-14s %-28s %-10s %-16s %s' "$region" "$id" "$engine" "$class" "$status")")
    fi
}

report_print_summary() {
    echo ""
    echo "=== RDS Fleet Audit Summary ==="
    echo "Instances scanned : $TOTAL_INSTANCES"
    echo "Instances flagged : $TOTAL_FLAGGED"
    echo "  NO_SNAPSHOT          : $COUNT_NO_SNAPSHOT"
    echo "  STALE_SNAPSHOT       : $COUNT_STALE_SNAPSHOT"
    echo "  WRONG_INSTANCE_CLASS : $COUNT_WRONG_CLASS"
    echo "  MISSING_TAGS         : $COUNT_MISSING_TAGS"
    echo ""

    if [[ "${#FLAGGED_LINES[@]}" -gt 0 ]]; then
        printf '%-14s %-28s %-10s %-16s %s\n' "REGION" "DB_INSTANCE_ID" "ENGINE" "CLASS" "ISSUES"
        printf '%s\n' "${FLAGGED_LINES[@]}"
        echo ""
    fi

    echo "Full report written to: $REPORT_FILE"
}
