#!/bin/bash
# Run from the data worktree. Only the monitor owns history and status.
set -euo pipefail
ref=refs/heads/data
base=$(git rev-parse --verify -q HEAD || true)
for attempt in {1..6}; do
    git add -- data/history.json data/status.json
    # A parentless commit keeps only the latest tree and the rolling JSON history.
    snapshot=$(git commit-tree "$(git write-tree)" -m "Status at $(date -u +%FT%TZ)")
    # An empty lease on the first run requires the branch to be absent.
    if git push --force-with-lease="$ref:$base" origin "$snapshot:$ref"; then
        exit 0
    fi
    sleep "$((attempt + RANDOM % 4))"
    git fetch --no-tags --depth=1 origin "$ref"
    latest=$(git rev-parse FETCH_HEAD)
    if [[ -z "$base" ]] || ! git diff --quiet "$base" "$latest" -- data/history.json data/status.json; then
        echo "Another writer changed the monitor data. Refusing to overwrite it." >&2
        exit 1
    fi
    # Refresh only the index so newer heartbeats survive and our files stay on disk.
    git read-tree "$latest"
    base=$latest
done
echo "Failed to publish the data snapshot after six attempts." >&2
exit 1
