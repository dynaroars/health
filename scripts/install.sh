#!/bin/sh
# Keep the whole installation in one command so a truncated pipe cannot start it.
set -eu
install_health() {
python3 - <<'PY'
import getpass
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile

os.umask(0o077)
slug = socket.gethostname().split(".")[0].lower()
if slug not in ("prime", "taco", "boba", "pizza", "sushi"):
    raise SystemExit(f"Unknown host {slug}. Run this on a ROARS server.")
for tool in ("curl", "openssl", "crontab", "flock"):
    if not shutil.which(tool):
        raise SystemExit(f"Missing {tool}. Ask the server administrator to install it.")

def crontab():
    result = subprocess.run(["crontab", "-l"], capture_output=True, text=True,
                            env=dict(os.environ, LC_ALL="C"))
    if result.returncode and not result.stderr.startswith("no crontab for "):
        raise SystemExit(result.stderr or "Cannot read crontab")
    return result.stdout

original = crontab()
lines = []
legacy = []
marker = f"# roars-health {slug}"
for line in original.splitlines():
    if line.endswith(marker):
        continue
    if not line.lstrip().startswith("#") and re.search(r"\bheartbeat\.py\b", line):
        pattern = (
            r"\s*\*/5\s+\*\s+\*\s+\*\s+\*\s+"
            r"(?:(?:GH_TOKEN|GITHUB_TOKEN|REPO)=\S+\s+)*"
            r"(?:/\S*/)?python3\s+\S*heartbeat\.py\s+" + slug
            + r"(?:\s+>>?\s*\S+(?:\s+2>&1)?)?\s*"
        )
        if not re.fullmatch(pattern, line):
            raise SystemExit("Custom heartbeat job found. Remove it with crontab -e before installing.")
        legacy.append(line)
        continue
    lines.append(line)

directory = Path.home() / ".local" / "share" / "roars-health" / slug
directory.mkdir(parents=True, exist_ok=True)
directory.chmod(0o700)
os.chdir(directory)

def save(name, content):
    with tempfile.NamedTemporaryFile(mode="w", dir=".", delete=False) as f:
        f.write(content)
    os.replace(f.name, name)

token = Path("token").read_text().strip() if Path("token").exists() else ""
for line in legacy:
    match = re.search(r"\b(?:GH_TOKEN|GITHUB_TOKEN)=['\"]?([\w-]+)['\"]?\s", line)
    if match:
        token = match[1]
if not token:
    with open("/dev/tty", "w") as tty:
        token = getpass.getpass("ROARS health repository token: ", stream=tty).strip()
if not token:
    raise SystemExit("A repository token is required.")

save("public.pem", """\
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE/n+gcDPj5M+jvoY/TwAB6dRyoWw+
daurBZ9MJERqjEWACJFUVnIeStWmrPNrHvFt2p06SFdwwwcAg1URWQnZTA==
-----END PUBLIC KEY-----
""")
save("run.sh", r"""#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")"
exec 9>lock
flock -n 9 || exit 1
base=https://health.roars.dev
fetch() {
    curl -qfsS --max-time 15 "$base/$1" -o "$2"
}
publish() {
    GH_TOKEN="$token" REPO=dynaroars/health python3 -I "$1" "$(basename "$PWD")"
}
token=${INSTALL_TOKEN:-$(cat token)}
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
""")

if subprocess.run(["sh", "./run.sh"], env=dict(os.environ, INSTALL_TOKEN=token)).returncode:
    raise SystemExit("Heartbeat failed. Check the token and network. Cron unchanged.")
if crontab() != original:
    raise SystemExit("Crontab changed during setup. Run the installer again.")
save("token", token + "\n")
lines.append(f'*/5 * * * * sh "$HOME/.local/share/roars-health/{slug}/run.sh" >/dev/null {marker}')
subprocess.run(["crontab", "-"], input="\n".join(lines) + "\n", text=True, check=True)
print(f"Installed on {slug}. Heartbeats and signed update checks run every five minutes.")
PY
}
install_health
