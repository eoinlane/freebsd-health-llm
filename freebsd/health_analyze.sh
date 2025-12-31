#!/bin/sh
PATH="/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
export PATH
set -eu
umask 007

# === CONFIG ===
OLLAMA_HOST="${OLLAMA_HOST:-eoin@192.168.0.45}"
MODEL="${MODEL:-llama3.2:1b}"
CTX="${OLLAMA_NUM_CTX:-512}"
THREADS="${OLLAMA_NUM_THREADS:-4}"
PREDICT="${PREDICT:-220}"

PROMPT_FILE="/usr/local/etc/ollama/freebsd_health_prompt.txt"
SNAPSHOT_DIR="/var/log/health"

# Who should own the SSH key / run the remote call?
RUN_AS_USER="${RUN_AS_USER:-eoin}"

# === PICK LATEST RAW SNAPSHOT ===
LATEST_SNAPSHOT="$(
  ls -1t "${SNAPSHOT_DIR}"/snap-*.txt 2>/dev/null \
  | grep -v '\.analysis\.txt$' \
  | head -n 1 || true
)"

[ -n "${LATEST_SNAPSHOT}" ] || { echo "No snapshot found in ${SNAPSHOT_DIR}" >&2; exit 1; }
[ -f "${PROMPT_FILE}" ] || { echo "Missing prompt file: ${PROMPT_FILE}" >&2; exit 1; }

ANALYSIS_OUT="${LATEST_SNAPSHOT%.txt}.analysis.txt"
TMP="${SNAPSHOT_DIR}/.health_analyze.$$"
ERR="${TMP}.ssh.err"
PROMPT_DUMP="${SNAPSHOT_DIR}/.health_prompt.$$"

# === SKIP WORK IF NOTHING CHANGED ===
if [ -f "${ANALYSIS_OUT}" ] && [ "${LATEST_SNAPSHOT}" -ot "${ANALYSIS_OUT}" ]; then
  echo "Snapshot already analyzed; skipping"
  exit 0
fi

# Ensure log dir perms are compatible with our dumps
mkdir -p "${SNAPSHOT_DIR}"
chown root:eoin "${SNAPSHOT_DIR}" 2>/dev/null || true
chmod 0770 "${SNAPSHOT_DIR}" 2>/dev/null || true

# === BUILD A UNIQUE TRIPWIRE (PROVES PAYLOAD REACHED MODEL) ===
TS="$(date -u '+%Y%m%dT%H%M%SZ')"
TRIPWIRE="TRIPWIRE_${$}_${TS}"
# === BUILD PROMPT DETERMINISTICALLY ===
{
  printf "%s\n" \
    "=== TRIPWIRE ===" \
    "If you see the exact string '${TRIPWIRE}' anywhere: verdict=CRIT; top_issues must include EXACTLY '${TRIPWIRE}' (full string); actions=[]" \
    "${TRIPWIRE}" \
    ""

  cat "${PROMPT_FILE}"
  echo
  echo "=== FULL SNAPSHOT (RAW) ==="
  cat "${LATEST_SNAPSHOT}"
  echo
  echo "=== OUTPUT FORMAT (STRICT) ==="
  echo 'Return ONE JSON object only: {"verdict":"OK|WARN|CRIT","top_issues":["string"],"actions":["string"]}'
} > "${PROMPT_DUMP}"

[ -s "${PROMPT_DUMP}" ] || {
  echo "PROMPT_DUMP write failed: ${PROMPT_DUMP}" >&2
  ls -ld "${SNAPSHOT_DIR}" >&2 || true
  ls -l "${SNAPSHOT_DIR}" >&2 || true
  exit 1
}

# === RUN ALL SSH/MODEL CALLS AS THE KEY-OWNER USER (EVEN IF SCRIPT RUNS UNDER sudo) ===
run_as_user() {
  # usage: run_as_user <command string>
  if [ "$(id -un)" = "${RUN_AS_USER}" ]; then
    sh -c "$1"
  else
    sudo -u "${RUN_AS_USER}" sh -c "$1"
  fi
}

# === FAST FAIL SSH CHECK (as eoin) ===
run_as_user "ssh -o BatchMode=yes -o ConnectTimeout=3 '${OLLAMA_HOST}' true" >/dev/null 2>&1 || {
  echo "SSH to ${OLLAMA_HOST} failed for user ${RUN_AS_USER} (BatchMode)" >&2
  exit 1
}

# === SEND EXACT BYTES TO VM ===
run_as_user "cat '${PROMPT_DUMP}' | ssh -T -o BatchMode=yes -o ConnectTimeout=3 '${OLLAMA_HOST}' \
  'MODEL=${MODEL} CTX=${CTX} THREADS=${THREADS} PREDICT=${PREDICT} python3 -u ~/health_api_call.py'" \
  > "${TMP}" 2> "${ERR}" || {
    rc=$?
    echo "SSH/model failed rc=${rc}" >&2
    echo "---- ssh stderr (last 200) ----" >&2
    tail -n 200 "${ERR}" >&2 || true
    echo "Kept: ${TMP} ${ERR} ${PROMPT_DUMP}" >&2
    exit 1
  }

# === DEBUG (optional, safe) ===
echo "[health_analyze] tripwire=${TRIPWIRE}" >&2
echo "[health_analyze] prompt_bytes=$(wc -c < "${PROMPT_DUMP}" | tr -d ' ')" >&2
echo "[health_analyze] out_bytes=$(wc -c < "${TMP}" | tr -d ' ')" >&2
echo "[health_analyze] err_bytes=$(wc -c < "${ERR}" | tr -d ' ')" >&2

[ -s "${TMP}" ] || {
  echo "Empty analysis output (model returned nothing)" >&2
  echo "Kept: ${TMP} ${ERR} ${PROMPT_DUMP}" >&2
  exit 1
}

# === STRICT JSON SCHEMA VALIDATION ===
python3 - <<'PY' "${TMP}" "${TRIPWIRE}"
import json, sys
path = sys.argv[1]
trip = sys.argv[2]
raw = open(path, "r", encoding="utf-8", errors="replace").read().strip()

# Must be JSON object only
try:
    d = json.loads(raw)
except Exception as e:
    print("Model output is not valid JSON:", e, file=sys.stderr)
    print("First 400 chars:", raw[:400], file=sys.stderr)
    sys.exit(1)

if set(d.keys()) != {"verdict","top_issues","actions"}:
    print("SCHEMA_INVALID keys:", sorted(d.keys()), file=sys.stderr)
    sys.exit(1)

if d["verdict"] not in ("OK","WARN","CRIT"):
    print("SCHEMA_INVALID verdict:", d["verdict"], file=sys.stderr)
    sys.exit(1)

if not isinstance(d["top_issues"], list) or len(d["top_issues"]) > 3 or not all(isinstance(x,str) for x in d["top_issues"]):
    print("SCHEMA_INVALID top_issues:", d["top_issues"], file=sys.stderr)
    sys.exit(1)

if not isinstance(d["actions"], list) or len(d["actions"]) > 3 or not all(isinstance(x,str) for x in d["actions"]):
    print("SCHEMA_INVALID actions:", d["actions"], file=sys.stderr)
    sys.exit(1)

# If tripwire exists anywhere in the prompt we sent, model MUST respond CRIT and include it.
# (This proves the model saw the whole payload.)
# Note: tripwire is in the prompt header, so it always exists.
if d["verdict"] != "CRIT":
    print("TRIPWIRE_CHECK_FAILED expected verdict=CRIT", file=sys.stderr)
    print("got:", d, file=sys.stderr)
    sys.exit(1)

if trip not in d["top_issues"]:
    print("TRIPWIRE_CHECK_FAILED expected tripwire EXACTLY in top_issues", file=sys.stderr)
    print("expected:", trip, file=sys.stderr)
    print("got top_issues:", d["top_issues"], file=sys.stderr)
    sys.exit(1)
print(json.dumps(d, separators=(",",":")))
PY

rm -f "${ERR}"
mv "${TMP}" "${ANALYSIS_OUT}"
chmod 0640 "${ANALYSIS_OUT}" 2>/dev/null || true

echo "Analysis written to ${ANALYSIS_OUT}"

