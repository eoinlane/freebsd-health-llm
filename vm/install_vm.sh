#!/bin/sh
set -eu

# --- configurable bits ---
VM_HOST="${VM_HOST:-eoin@192.168.0.45}"
REMOTE_API="${REMOTE_API:-/home/eoin/health_api_call.py}"
REMOTE_PROVE="${REMOTE_PROVE:-/home/eoin/prove_exec.py}"
# -------------------------

echo "[vm-install] copying health_api_call.py to ${VM_HOST}:${REMOTE_API}"
scp -o BatchMode=yes vm/health_api_call.py "${VM_HOST}:${REMOTE_API}"
ssh -T -o BatchMode=yes "${VM_HOST}" "chmod 700 '${REMOTE_API}' && head -n 3 '${REMOTE_API}'"

if [ -f "vm/prove_exec.py" ]; then
  echo "[vm-install] copying prove_exec.py to ${VM_HOST}:${REMOTE_PROVE}"
  scp -o BatchMode=yes vm/prove_exec.py "${VM_HOST}:${REMOTE_PROVE}" || true
  ssh -T -o BatchMode=yes "${VM_HOST}" "chmod 700 '${REMOTE_PROVE}' && head -n 2 '${REMOTE_PROVE}'" || true
fi

echo "[vm-install] checking Ollama listener on VM (127.0.0.1:11434)"
ssh -T -o BatchMode=yes "${VM_HOST}" "curl -sS --max-time 2 http://127.0.0.1:11434/api/tags | head -c 200; echo" \
  || { echo "ERROR: Ollama not reachable on VM loopback (127.0.0.1:11434)" >&2; exit 1; }

echo "[vm-install] done"
