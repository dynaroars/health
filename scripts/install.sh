#!/bin/sh
# Keep the whole installation in one command so a truncated pipe cannot start it.
set -eu
install_health() {
python3 -I - "$@" <<'PY'
import getpass
import os
from pathlib import Path
import pwd
import re
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time

os.umask(0o077)
slug = socket.gethostname().split(".")[0].lower()
if slug not in ("prime", "taco", "boba", "pizza", "sushi"):
    raise SystemExit(f"Unknown host {slug}. Run this on a ROARS server.")
cron_path = "/usr/local/bin:/usr/bin:/bin:/usr/local/nvidia/bin:/usr/local/cuda/bin"
os.environ["PATH"] = cron_path
if sys.argv[1:] not in ([], ["--check"]):
    raise SystemExit("Usage: sh install.sh [--check]")
check_only = bool(sys.argv[1:])
uid = os.geteuid()
account = pwd.getpwuid(uid).pw_name
print(f"Checking {slug} as {account}.", flush=True)
if uid == 0 and not check_only:
    raise SystemExit("Run without sudo to install, or use --check to inspect local user crontabs.")
for tool in (["crontab"] if check_only else ["python3", "curl", "openssl", "crontab", "flock", "timeout"]):
    if not shutil.which(tool):
        raise SystemExit(f"Missing {tool}. Ask the server administrator to install it.")

def crontab(user=None):
    args = ["-u", user] if user else []
    result = subprocess.run(["crontab", *args, "-l"], capture_output=True, text=True,
                            env=dict(os.environ, LC_ALL="C"))
    if result.returncode and not result.stderr.startswith("no crontab for "):
        raise SystemExit(result.stderr or "Cannot read crontab")
    return result.stdout

def report(user, entries):
    pattern = rf"(?:^|[\s/])heartbeat\.py\s+{slug}(?:\s|$)|/roars-health/{slug}/run\.sh(?:[\"'\s]|$)"
    count = sum(bool(re.search(pattern, line.split("#", 1)[0])) for line in entries.splitlines())
    if count:
        print(f"Heartbeat cron owner on {slug}: {user} ({count} matching job{'s' if count != 1 else ''}).", flush=True)
    return count

if uid == 0:
    spool = Path("/var/spool/cron")
    if (spool / "crontabs").is_dir():
        spool /= "crontabs"
    if not spool.is_dir():
        raise SystemExit("Cannot locate the local cron spool.")
    users = {p.name for p in spool.iterdir() if p.is_file() and not p.is_symlink()}
    matches = sum(report(user, crontab(user)) for user in sorted(users))
    if not matches:
        print("No matching heartbeat in local user crontabs.")
    sys.exit(0)

def other_accounts():
    # Inspect only file metadata. Ignore links, stale markers and mismatched UIDs.
    tmp = Path("/tmp")
    legacy = tmp / "health-heartbeat.log"
    for path in [*tmp.glob("roars-health-[0-9]*"), legacy]:
        try:
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_uid == uid:
                continue
            if path != legacy and path.name != f"roars-health-{info.st_uid}":
                continue
            owner = pwd.getpwuid(info.st_uid).pw_name
        except (OSError, KeyError):
            continue
        if 0 <= time.time() - info.st_mtime < 900:
            yield owner
        elif path == legacy:
            print(f"The old log belongs to {owner}, but it is stale.", flush=True)


original = crontab()
if not report(account, original):
    print(f"No heartbeat in {account}'s crontab.", flush=True)
    owners = sorted(set(other_accounts()))
    if owners:
        print(f"Recent heartbeat on {slug} came from {', '.join(owners)}.", flush=True)
        print(f"You are signed in as {account}. Run the installer as the heartbeat owner. No changes made.")
        sys.exit(0 if check_only else 1)
    print("No recent local owner information. Other users' crontabs are private.", flush=True)
    print("An administrator can run sudo sh install.sh --check on a reviewed local copy.", flush=True)
if check_only:
    sys.exit(0)

lines = []
old_dir = Path.home() / ".config" / "health-heartbeat"
old_job = (rf"\*/5 \* \* \* \* set -a; \. {re.escape(str(old_dir))}/env; set \+a; "
           rf"\S*/python3 {re.escape(str(old_dir))}/heartbeat\.py {slug} "
           r">> /tmp/health-heartbeat\.log 2>&1 # health-heartbeat")
legacy_token = ""
marker = f"# roars-health {slug}"
for line in original.splitlines():
    if line.startswith("*/5 * * * * sh ") and line.endswith(marker):
        continue
    if re.fullmatch(old_job, line):
        # Parse the previous setup script's data without executing shell code.
        settings = dict(field.split("=", 1) for field in
                        (old_dir / "env").read_text().splitlines() if "=" in field)
        if settings.get("REPO") != "dynaroars/health":
            raise SystemExit("Existing heartbeat uses a different repository. Cron unchanged.")
        legacy_token = settings.get("GH_TOKEN", "")
        continue
    if not line.lstrip().startswith("#") and re.search(r"\bheartbeat\.py\b", line):
        pattern = (
            r"\s*\*/5\s+\*\s+\*\s+\*\s+\*\s+"
            r"(?:(?:(?:GH_TOKEN|GITHUB_TOKEN)=\S+|REPO=dynaroars/health)\s+)*"
            r"(?:/\S*/)?python3\s+(?:\S*/)?heartbeat\.py\s+" + slug
            + r"(?:\s+>>?\s*\S+(?:\s+2>&1)?)?\s*"
        )
        if not re.fullmatch(pattern, line):
            raise SystemExit("Custom heartbeat job found. Review it with crontab -e. Cron unchanged.")
        match = re.search(r"\b(?:GH_TOKEN|GITHUB_TOKEN)=['\"]?([\w-]+)['\"]?\s", line)
        if match:
            legacy_token = match[1]
        continue
    lines.append(line)

directory = Path.home() / ".local" / "share" / "roars-health" / slug
directory.mkdir(parents=True, exist_ok=True)
directory.chmod(0o700)
os.chdir(directory)

token = Path("token").read_text().strip() if Path("token").exists() else legacy_token
if not token:
    try:
        with open("/dev/tty", "w") as tty:
            token = getpass.getpass("ROARS health repository token: ", stream=tty).strip()
    except (OSError, EOFError):
        raise SystemExit("Run the installer in an interactive terminal to enter the token.")
if not token:
    raise SystemExit("A repository token is required.")

public_key = """\
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE/n+gcDPj5M+jvoY/TwAB6dRyoWw+
daurBZ9MJERqjEWACJFUVnIeStWmrPNrHvFt2p06SFdwwwcAg1URWQnZTA==
-----END PUBLIC KEY-----
"""
runner = f"""#!/bin/sh
export PATH={cron_path}
""" + r"""
set -eu
umask 077
cd "$(dirname "$0")"
exec 9>lock
flock -w 15 9 || { echo "Another heartbeat is running." >&2; exit 1; }
base=https://health.roars.dev
fetch() {
    curl -qfsS --max-time 15 "$base/$1" -o "$2"
}
publish() {
    GH_TOKEN="$token" REPO=dynaroars/health timeout -k 5 110 python3 -I "$1" "$(basename "$PWD")" 9>&-
}
token=$(cat token)
[ -n "$token" ] || { echo "Missing heartbeat token." >&2; exit 1; }
trap 'rm -f candidate.py candidate.sig' EXIT
if fetch heartbeat.py candidate.py && ! cmp -s candidate.py heartbeat.py &&
   fetch heartbeat.sig candidate.sig &&
   openssl dgst -sha256 -verify public.pem -signature candidate.sig candidate.py &&
   publish candidate.py; then
    mv candidate.py heartbeat.py
else
    test -f heartbeat.py || { echo "No working heartbeat available." >&2; exit 1; }
    publish heartbeat.py
fi
"""

# Test a clean installation first, even when an older copy can still upload.
with tempfile.TemporaryDirectory(dir=directory) as tmp:
    stage = Path(tmp) / slug
    stage.mkdir()
    (stage / "public.pem").write_text(public_key)
    (stage / "run.sh").write_text(runner)
    (stage / "token").write_text(token + "\n")
    result = subprocess.run(["/bin/sh", "./run.sh"], cwd=stage,
                            env={"HOME": str(Path.home()), "PATH": cron_path})
    if result.returncode:
        raise SystemExit("Heartbeat failed. Check the token and network. Cron unchanged.")
    if crontab() != original:
        raise SystemExit("Crontab changed during setup. Run the installer again.")
    for name in ("public.pem", "heartbeat.py", "token", "run.sh"):
        os.replace(stage / name, name)
lines.append(f'*/5 * * * * sh "$HOME/.local/share/roars-health/{slug}/run.sh" >/dev/null {marker}')
subprocess.run(["crontab", "-"], input="\n".join(lines) + "\n", text=True, check=True)
print(f"Installed on {slug} as {account}. Heartbeats and signed update checks run every five minutes.")
PY
}
{ install_health "$@"; }
