#!/bin/bash
set -euo pipefail

LABEL="com.tinzia.openpocketpro.gateway"
CONFIG="$HOME/.pocket-libre/config.toml"
SUPPORT="$HOME/Library/Application Support/OpenPocketPro"
SOURCE="$SUPPORT/source"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"
LOGS="$SUPPORT/logs"
PLIST="$LAUNCH_AGENTS/$LABEL.plist"

POCKET_BIN="$(command -v pocket-libre || true)"
if [[ -z "$POCKET_BIN" ]]; then
  echo "Install Pocket Libre 1.3.0 first and run this script from a shell where pocket-libre is on PATH." >&2
  exit 1
fi
if [[ ! -f "$CONFIG" ]]; then
  echo "Existing Pocket pairing config was not found at $CONFIG. This installer will not reset or recreate pairing." >&2
  exit 1
fi
if ! "$POCKET_BIN" watch --help 2>&1 | grep -q -- '--upload'; then
  echo "The installed Pocket Libre does not support watch --upload. Update it before installing this gateway." >&2
  exit 1
fi
if ! command -v git >/dev/null; then
  echo "Git is required to load the local gateway status reporter." >&2
  exit 1
fi

mkdir -p "$SUPPORT" "$LAUNCH_AGENTS" "$LOGS"
if [[ ! -d "$SOURCE/.git" ]]; then
  git clone --depth 1 https://github.com/Tinzia-Labs/OpenPocketPro.git "$SOURCE"
else
  git -C "$SOURCE" pull --ff-only origin main
fi

read -r -s -p "OpenPocketPro MacBook upload key: " UPLOAD_KEY
echo
if [[ ! "$UPLOAD_KEY" =~ ^[a-fA-F0-9]{64}$ ]]; then
  unset UPLOAD_KEY
  echo "The upload key must be the 64-character key shown in Account settings." >&2
  exit 1
fi

umask 077
printf 'POCKET_SERVER=https://pocket.tinzia.com\nPOCKET_UPLOAD_KEY=%s\nPOCKET_LIBRE_BIN=%s\n' \
  "$UPLOAD_KEY" "$POCKET_BIN" > "$SUPPORT/gateway.env"
unset UPLOAD_KEY
cat > "$SUPPORT/run-gateway.sh" <<'RUN'
#!/bin/bash
set -euo pipefail
umask 077
SUPPORT="$HOME/Library/Application Support/OpenPocketPro"
set -a
. "$SUPPORT/gateway.env"
set +a
export PYTHONPATH="$SUPPORT/source/src${PYTHONPATH:+:$PYTHONPATH}"
exec "$POCKET_LIBRE_BIN" watch --upload --interval 30
RUN
chmod 700 "$SUPPORT/run-gateway.sh"
chmod 600 "$SUPPORT/gateway.env"

export LABEL PLIST SUPPORT LOGS
python3 - <<'PY'
import os
import plistlib
from pathlib import Path

support = Path(os.environ["SUPPORT"])
plist = {
    "Label": os.environ["LABEL"],
    "ProgramArguments": ["/bin/bash", str(support / "run-gateway.sh")],
    "RunAtLoad": True,
    "KeepAlive": True,
    "ProcessType": "Background",
    "StandardOutPath": str(Path(os.environ["LOGS"]) / "gateway.log"),
    "StandardErrorPath": str(Path(os.environ["LOGS"]) / "gateway-error.log"),
}
with open(os.environ["PLIST"], "wb") as stream:
    plistlib.dump(plist, stream, fmt=plistlib.FMT_XML)
os.chmod(os.environ["PLIST"], 0o600)
PY

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart -k "gui/$(id -u)/$LABEL"
echo "Gateway installed. Pairing credentials were left in $CONFIG."
echo "Logs: $LOGS/gateway.log and $LOGS/gateway-error.log"
