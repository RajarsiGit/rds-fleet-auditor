#!/usr/bin/env bash
# Compliance checks: instance class, required tags, snapshot recency.
# Expects config.sh to have been sourced first (ALLOWED_CLASSES_FILE, REQUIRED_TAGS_FILE).

ALLOWED_CLASSES=()
REQUIRED_TAGS=()

# Reads a config list file into the given array name, skipping blank lines and comments.
load_list_file() {
    local file="$1"
    local -n out_array="$2"
    out_array=()

    if [[ ! -f "$file" ]]; then
        echo "error: config file not found: $file" >&2
        exit 2
    fi

    while IFS= read -r line; do
        line="${line%%#*}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" ]] && continue
        out_array+=("$line")
    done < "$file"
}

load_checks_config() {
    load_list_file "$ALLOWED_CLASSES_FILE" ALLOWED_CLASSES
    load_list_file "$REQUIRED_TAGS_FILE" REQUIRED_TAGS
}

# Returns 0 (true) if the instance class matches one of the allowed glob patterns.
is_class_allowed() {
    local class="$1"
    local pattern
    for pattern in "${ALLOWED_CLASSES[@]}"; do
        # shellcheck disable=SC2053
        if [[ "$class" == $pattern ]]; then
            return 0
        fi
    done
    return 1
}

# Prints a comma-separated list of required tag keys missing from the instance's TagList JSON.
# Prints nothing if none are missing.
missing_tags_for_instance() {
    local tags_json="$1"
    local present_keys
    present_keys=$(jq -r '.[]?.Key' <<<"$tags_json")

    local missing=()
    local tag
    for tag in "${REQUIRED_TAGS[@]}"; do
        if ! grep -qxF "$tag" <<<"$present_keys"; then
            missing+=("$tag")
        fi
    done

    local IFS=,
    echo "${missing[*]}"
}

# Populates SNAPSHOT_LAST_DATE and SNAPSHOT_AGE_DAYS globals for a given instance.
# SNAPSHOT_LAST_DATE is empty if the instance has no snapshots at all.
get_snapshot_status() {
    local region="$1"
    local instance_id="$2"

    SNAPSHOT_LAST_DATE=""
    SNAPSHOT_AGE_DAYS=""

    local snapshot_times
    snapshot_times=$(aws rds describe-db-snapshots \
        --region "$region" \
        --db-instance-identifier "$instance_id" \
        --query 'DBSnapshots[].SnapshotCreateTime' \
        --output text 2>/dev/null) || true

    [[ -z "$snapshot_times" ]] && return

    local latest
    latest=$(tr '\t' '\n' <<<"$snapshot_times" | sort -r | head -n1)
    [[ -z "$latest" ]] && return

    local now_epoch snap_epoch
    now_epoch=$(date -u +%s)
    snap_epoch=$(date -u -d "$latest" +%s 2>/dev/null) || return

    SNAPSHOT_LAST_DATE="$latest"
    SNAPSHOT_AGE_DAYS=$(( (now_epoch - snap_epoch) / 86400 ))
}
