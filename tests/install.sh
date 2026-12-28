#!/bin/sh
# Exercise the actual installer with a disposable home, cron spool and upload stub.
set -eu
cd "$(dirname "$0")/.."

HOME=$(mktemp -d)
export HOME
ln -s "$PWD/scripts" "$HOME/source"
trap 'rm -rf "$HOME"' EXIT
export PATH="$HOME:$PATH"
cat > "$HOME/crontab" <<'SH'
#!/bin/sh
case "$1" in
  -l) cat "$HOME/cron" ;;
  -u) cat "$HOME/spool/$2" ;;
  -) cat > "$HOME/cron" ;;
  *) exit 1 ;;
esac
SH
cat > "$HOME/curl" <<'SH'
#!/bin/sh
set -eu
cp "$HOME/source/${4##*/}" "$6"
if [ -e "$HOME/corrupt" ] && [ "$6" = candidate.py ]; then echo bad >> "$6"; fi
SH
cat > "$HOME/python3" <<'SH'
#!/bin/sh
set -eu
if [ "$2" = - ]; then
    sed 's|Path("/tmp")|Path.home()|; s|/tmp/health-heartbeat.log|'"$HOME"'/old.log|; s|/var/spool/cron|'"$HOME"'/spool|; s/socket.gethostname()/"Prime.lab"/; s|^cron_path = "|cron_path = "'"$HOME"':|' > "$HOME/installer.py"
    grep -Fq "cron_path = \"$HOME:" "$HOME/installer.py"
    shift 2
    /usr/bin/python3 -I "$HOME/installer.py" "$@"
else
    test "$GH_TOKEN" = test_token
    test "$3" = prime
    echo "$2" >> "$HOME/runs"
    test ! -f "$HOME/fail"
fi
SH
chmod +x "$HOME/crontab" "$HOME/curl" "$HOME/python3"
old="$HOME/.config/health-heartbeat"
new="$HOME/.local/share/roars-health/prime"
mkdir -p "$old"
printf 'GH_TOKEN=test_token\nREPO=dynaroars/health\n' > "$old/env"
echo '1 2 * * * date' > "$HOME/cron"
echo "*/5 * * * * set -a; . $old/env; set +a; /usr/bin/python3 $old/heartbeat.py prime >> /tmp/health-heartbeat.log 2>&1 # health-heartbeat" >> "$HOME/cron"
cp "$HOME/cron" "$HOME/original"
sh scripts/install.sh --check > "$HOME/result"
grep -Fq "owner on prime: $(id -un)" "$HOME/result"
test ! -e "$new"
test ! -e "$HOME/runs"
cmp "$HOME/original" "$HOME/cron"
touch "$HOME/fail"
if sh scripts/install.sh; then exit 1; fi
cmp "$HOME/original" "$HOME/cron"
rm "$HOME/fail"
sh scripts/install.sh
sh scripts/install.sh
sh scripts/install.sh --check | grep -q '1 matching job'
test "$(wc -l < "$HOME/cron")" -eq 2
grep -q 'date$' "$HOME/cron"
grep -q 'run.sh' "$HOME/cron"
test "$(stat -c %a "$new/token")" = 600
echo old > "$new/heartbeat.py"
touch "$HOME/corrupt"
sh "$new/run.sh"
grep -qx old "$new/heartbeat.py"
test "$(tail -1 "$HOME/runs")" = heartbeat.py
rm "$HOME/corrupt"
sh "$new/run.sh"
cmp "$new/heartbeat.py" scripts/heartbeat.py
rm "$new/token"
echo '*/5 * * * * GH_TOKEN=test_token REPO=dynaroars/health /usr/bin/python3 /opt/heartbeat.py prime' > "$HOME/cron"
sh scripts/install.sh
test "$(cat "$new/token")" = test_token
echo '*/5 * * * * python3 /opt/heartbeat.py prime --custom' > "$HOME/cron"
if sh scripts/install.sh; then exit 1; fi
grep -q custom "$HOME/cron"
mkdir "$HOME/spool"
cp "$HOME/original" "$HOME/spool/legacy"
echo '*/5 * * * * GH_TOKEN=test_token python3 heartbeat.py prime' > "$HOME/spool/other"
echo '# python3 heartbeat.py prime' > "$HOME/spool/inactive"
cp "$HOME/spool/inactive" "$HOME/cron"
sh scripts/install.sh --check > "$HOME/result"
grep -q 'No heartbeat' "$HOME/result"
sed 's/uid = os.geteuid()/uid = 0/' scripts/install.sh | sh -s -- --check > "$HOME/result"
grep -q 'prime: legacy' "$HOME/result"
grep -q 'prime: other' "$HOME/result"
if grep -Eq 'test_token|inactive' "$HOME/result"; then exit 1; fi

# Simulate a second login using the regular no-argument installer.
cp "$HOME/cron" "$HOME/before"
cp "$HOME/runs" "$HOME/uploads"
owner=$(id -un)
marker="$HOME/roars-health-$(id -u)"
for evidence in "$marker" "$HOME/health-heartbeat.log"; do
    touch "$evidence"
    if sed 's/uid = os.geteuid()/uid = 65534/' scripts/install.sh | sh > "$HOME/result" 2>&1; then exit 1; fi
    grep -Fq "came from $owner." "$HOME/result"
    if grep -q 'repository token' "$HOME/result"; then exit 1; fi
    cmp "$HOME/before" "$HOME/cron"
    cmp "$HOME/uploads" "$HOME/runs"
    touch -d '1 hour ago' "$evidence"
done
sed 's/uid = os.geteuid()/uid = 65534/' scripts/install.sh | sh -s -- --check > "$HOME/result"
grep -q 'No recent' "$HOME/result"
