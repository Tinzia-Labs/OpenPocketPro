#!/bin/bash
set -euo pipefail

LABEL="com.tinzia.openpocketpro.gateway"
CONFIG="$HOME/.pocket-libre/config.toml"
SUPPORT="$HOME/Library/Application Support/OpenPocketPro"
SOURCE="$SUPPORT/source"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"
LOGS="$SUPPORT/logs"
PLIST="$LAUNCH_AGENTS/$LABEL.plist"

umask 077
if [[ "$(uname -s)" != Darwin ]]; then
  echo "Run this installer on the paired Mac." >&2
  exit 1
fi
if [[ ! -f "$CONFIG" ]]; then
  echo "Existing Pocket pairing config was not found at $CONFIG. This installer will not reset or recreate pairing." >&2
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

RUNTIME="$SUPPORT/runtime/bin/python"
if [[ ! -x "$RUNTIME" ]]; then
  PYTHON_BIN=""
  for candidate in python3 python3.14 python3.13 python3.12 python3.11 python3.10; do
    if "$candidate" -c 'import sys; sys.exit(sys.version_info < (3,10))' 2>/dev/null; then
      PYTHON_BIN="$candidate"
      break
    fi
  done
  if [[ -z "$PYTHON_BIN" ]]; then
    echo "Python 3.10 or later is required on the paired Mac." >&2
    exit 1
  fi
  "$PYTHON_BIN" -m venv "$SUPPORT/runtime"
fi
"$RUNTIME" -m pip install --quiet 'bleak>=0.21' 'httpx>=0.27' rich tomli
if ! "$RUNTIME" -m pip install --quiet pyobjc-framework-CoreWLAN; then
  echo "CoreWLAN unavailable. Bluetooth fallback is enabled."
fi
PYTHONPATH="$SOURCE/src" "$RUNTIME" - <<'CHECK'
from pocket_libre import commands, gateway, watch
from pocket_libre.config import load_config, resolve_address, resolve_session_key
config = load_config()
if not resolve_address(config) or not resolve_session_key(config):
    raise SystemExit("Existing Pocket Libre pairing is incomplete.")
CHECK
read -r -s -p "Upload key (press Return to reuse saved key): " UPLOAD_KEY
echo
if [[ -z "$UPLOAD_KEY" && -f "$SUPPORT/gateway.env" ]]; then
  UPLOAD_KEY="$(sed -n 's/^POCKET_UPLOAD_KEY=//p' "$SUPPORT/gateway.env")"
fi
if [[ ! "$UPLOAD_KEY" =~ ^[a-fA-F0-9]{64}$ ]]; then
  echo "Create an upload key in Account settings." >&2
  exit 1
fi
printf 'POCKET_SERVER=https://pocket.tinzia.com\nPOCKET_UPLOAD_KEY=%s\n' "$UPLOAD_KEY" > "$SUPPORT/gateway.env"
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
exec "$SUPPORT/runtime/bin/python" -u -m pocket_libre.gateway
RUN
chmod 700 "$SUPPORT/run-gateway.sh"
chmod 600 "$SUPPORT/gateway.env"

export LABEL PLIST SUPPORT LOGS
"$RUNTIME" - <<'PY'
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
launchctl print "gui/$(id -u)/$LABEL" >/dev/null
echo "Gateway installed. Pairing credentials were left in $CONFIG."
echo "Logs: $LOGS/gateway.log and $LOGS/gateway-error.log"
