# Default settings for rds-fleet-auditor. Override any of these via audit.sh CLI flags.

# Max age (in days) a DB instance's most recent snapshot may be before it's flagged STALE_SNAPSHOT.
SNAPSHOT_MAX_AGE_DAYS=7

# Where CSV reports are written.
OUTPUT_DIR="reports"

# Files listing allowed instance-class patterns and required tag keys.
ALLOWED_CLASSES_FILE="config/allowed-instance-classes.txt"
REQUIRED_TAGS_FILE="config/required-tags.txt"
