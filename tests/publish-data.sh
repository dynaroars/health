#!/bin/bash
# Reproduce a heartbeat arriving after checkout using a private local remote.
set -euo pipefail
script=$(realpath "$(dirname "$0")/../scripts/publish-data.sh")
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
git init -q --bare "$tmp/remote"
git init -q -b main "$tmp/site"
cd "$tmp/site"
git remote add origin "file://$tmp/remote"
git commit -qm main --allow-empty
git worktree add -q --orphan -b data live
cd live
mkdir data
echo old > data/history.json
echo old > data/status.json
bash "$script"
git fetch --depth=1 origin refs/heads/data
git switch -q --detach FETCH_HEAD
initial=$(git rev-parse HEAD)
bash "$script"
git clone -q --branch data --depth=1 "file://$tmp/remote" "$tmp/server"
git fetch --depth=1 origin refs/heads/data
git switch -q --detach FETCH_HEAD
echo updated > data/history.json
echo updated > data/status.json
mkdir "$tmp/server/data/heartbeats"
echo fresh > "$tmp/server/data/heartbeats/prime.json"
git -C "$tmp/server" add data
git -C "$tmp/server" commit -qm heartbeat
git -C "$tmp/server" push -q origin data
bash "$script"
remote() { git --git-dir="$tmp/remote" "$@"; }
test "$(remote show data:data/heartbeats/prime.json)" = fresh
test "$(remote show data:data/history.json)" = updated
test "$(remote show data:data/status.json)" = updated
test "$(remote rev-list --count data)" = 2
test "$(remote rev-parse data^)" = "$initial"
# A stale monitor must not replace a newer history file.
echo stale > data/history.json
if bash "$script"; then exit 1; fi
test "$(remote show data:data/history.json)" = updated

# A fresh shallow checkout must be able to fetch the original parent.
git clone -q --branch data --depth=1 "file://$tmp/remote" "$tmp/next"
cd "$tmp/next"
echo next > data/history.json
bash "$script"
test "$(remote rev-list --count data)" = 2
test "$(remote rev-parse data^)" = "$initial"
test "$(remote show data:data/history.json)" = next
test "$(remote show data:data/heartbeats/prime.json)" = fresh
