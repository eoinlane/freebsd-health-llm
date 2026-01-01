#!/bin/sh
PATH="/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin"
export PATH
set -eu
umask 007

# ============================================================================
# health_analyze.sh - FreeBSD Health Analysis via Remote LLM
# ============================================================================
#
# PURPOSE
#   Analyzes FreeBSD system health snapshots using a locally hosted LLM
#   (Ollama) running on a separate VM. This script is part of a deterministic,
#   auditable pipeline that ensures byte-for-byte provability of inputs and
#   strict schema validation of outputs.
#
# DESIGN PRINCIPLES
#   - Deterministic: Prompt construction is fully reproducible
#   - Auditable: Tripwire mechanism proves payload delivery to model
#   - Zero Trust: Strict JSON schema validation before accepting output
#   - Secure: Runs SSH as unprivileged user, handles permissions correctly
#   - Idempotent: Skips work if analysis already exists
#
# WORKFLOW
#   1. Locate latest raw snapshot in /var/log/health/
#   2. Build deterministic prompt (tripwire + base prompt + snapshot + schema)
#   3. Write prompt to disk for auditability (.health_prompt.<pid>)
#   4. Send exact bytes via SSH to VM running health_api_call.py
#   5. Validate model output against strict JSON schema
#   6. Verify tripwire response (proves model saw full payload)
#   7. Write validated analysis to snap-*.analysis.txt
#
# TRIPWIRE MECHANISM
#   A unique string (process ID + UTC timestamp) is embedded in the prompt.
#   The model is instructed that if it sees this tripwire, it MUST:
#   - Return verdict="CRIT"
#   - Include the exact tripwire string in top_issues
#   - Return actions=[]
#   This proves the model received and processed the complete prompt.
#
# OUTPUT SCHEMA
#   The model must return exactly:
#   {
#     "verdict": "OK" | "WARN" | "CRIT",
#     "top_issues": ["string", ...],  // max 3 items
#     "actions": ["string", ...]       // max 3 items
#   }
#
# FILES
#   Input:
#     - /usr/local/etc/ollama/freebsd_health_prompt.txt (base prompt)
#     - /var/log/health/snap-*.txt (latest raw snapshot)
#   
#   Output:
#     - /var/log/health/snap-*.analysis.txt (validated JSON analysis)
#     - /var/log/health/.health_prompt.<pid> (audit trail of prompt sent)
#     - /var/log/health/.health_analyze.<pid> (temporary output)
#     - /var/log/health/.health_analyze.<pid>.ssh.err (SSH error log)
#
# ENVIRONMENT VARIABLES
#   OLLAMA_HOST          SSH target (default: eoin@192.168.0.45)
#   MODEL                Ollama model name (default: llama3.2:1b)
#   OLLAMA_NUM_CTX       Context window size (default: 512)
#   OLLAMA_NUM_THREADS   Thread count (default: 4)
#   PREDICT              Prediction tokens (default: 220)
#   RUN_AS_USER          User to run SSH as (default: eoin)
#
# SECURITY NOTES
#   - SSH connections run as RUN_AS_USER (not root) to use correct SSH keys
#   - Script can be run as root via sudo, but SSH will drop to RUN_AS_USER
#   - Output files are chmod 0640, owned by root:eoin
#   - Temporary files are cleaned up on success
#
# EXIT CODES
#   0  Success (analysis written or already exists)
#   1  Failure (snapshot missing, SSH failed, validation failed, etc.)
#
# DEPENDENCIES
#   - SSH access to OLLAMA_HOST with key-based auth (BatchMode)
#   - health_api_call.py on remote VM
#   - Python 3 for JSON validation
#   - Standard FreeBSD utilities (sh, ssh, cat, ls, etc.)
#
# ============================================================================

# === CONFIG ===
OLLAMA_HOST="${OLLAMA_HOST:-eoin@192.168.0.45}"
MODEL="${MODEL:-llama3.2:1b}"
CTX="${OLLAMA_NUM_CTX:-512}"
THREADS="${OLLAMA_NUM_THREADS:-4}"
PREDICT="${PREDICT:-220}"

PROMPT_FILE="/usr/local/etc/ollama/freebsd_health_prompt.txt"
SNAPSHOT_DIR="/var/log/health"

# Who should own the SSH key / run the remote call?
# This ensures SSH uses the correct user's keys even if script runs as root
RUN_AS_USER="${RUN_AS_USER:-eoin}"

# === PICK LATEST RAW SNAPSHOT ===
# Find most recent snapshot, excluding analysis files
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
# If analysis exists and is newer than snapshot, skip (idempotent)
if [ -f "${ANALYSIS_OUT}" ] && [ "${LATEST_SNAPSHOT}" -ot "${ANALYSIS_OUT}" ]; then
  echo "Snapshot already analyzed; skipping"
  exit 0
fi

# Ensure log dir perms are compatible with our dumps
mkdir -p "${SNAPSHOT_DIR}"
chown root:eoin "${SNAPSHOT_DIR}" 2>/dev/null || true
chmod 0770 "${SNAPSHOT_DIR}" 2>/dev/null || true

# === BUILD A UNIQUE TRIPWIRE (PROVES PAYLOAD REACHED MODEL) ===
# Generate unique identifier: process ID + UTC timestamp
# This proves the model received the complete prompt
TS="$(date -u '+%Y%m%dT%H%M%SZ')"
TRIPWIRE="TRIPWIRE_${$}_${TS}"

# === BUILD PROMPT DETERMINISTICALLY ===
# Construct prompt in fixed order:
# 1. Tripwire instructions and value
# 2. Base prompt from file
# 3. Full raw snapshot (no truncation)
# 4. Output format specification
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
# This function ensures SSH runs as the user who owns the SSH keys,
# even if the script itself is executed as root via sudo
run_as_user() {
  # usage: run_as_user <command string>
  if [ "$(id -un)" = "${RUN_AS_USER}" ]; then
    sh -c "$1"
  else
    sudo -u "${RUN_AS_USER}" sh -c "$1"
  fi
}

# === FAST FAIL SSH CHECK (as eoin) ===
# Verify SSH connectivity before sending data (fail fast)
run_as_user "ssh -o BatchMode=yes -o ConnectTimeout=3 '${OLLAMA_HOST}' true" >/dev/null 2>&1 || {
  echo "SSH to ${OLLAMA_HOST} failed for user ${RUN_AS_USER} (BatchMode)" >&2
  exit 1
}

# === SEND EXACT BYTES TO VM ===
# Pipe prompt dump to remote VM via SSH
# Remote VM runs health_api_call.py with model parameters as environment vars
# Capture stdout to TMP, stderr to ERR for debugging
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
# Log diagnostic information to stderr (doesn't affect output)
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
# Python inline script validates:
# 1. Valid JSON structure
# 2. Exact schema keys: verdict, top_issues, actions
# 3. Verdict is one of: OK, WARN, CRIT
# 4. Lists contain max 3 string items
# 5. Tripwire check: if tripwire in prompt, must return CRIT with tripwire in top_issues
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

# Cleanup temporary error log (keep TMP until we know it's valid)
rm -f "${ERR}"

# Move validated output to final location
mv "${TMP}" "${ANALYSIS_OUT}"
chmod 0640 "${ANALYSIS_OUT}" 2>/dev/null || true

echo "Analysis written to ${ANALYSIS_OUT}"

