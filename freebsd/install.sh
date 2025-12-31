#!/bin/sh
set -eu

# --- configurable bits ---
USER_NAME="${USER_NAME:-eoin}"
GROUP_NAME="${GROUP_NAME:-eoin}"

DEST_SBIN="/usr/local/sbin"
DEST_PROMPT_DIR="/usr/local/etc/ollama"
DEST_PROMPT="${DEST_PROMPT_DIR}/freebsd_health_prompt.txt"

LOGDIR="/var/log/health"
# -------------------------

# Must run as root on FreeBSD
if [ "$(id -u)" -ne 0 ]; then
  echo "ERROR: run as root: sudo sh freebsd/install.sh" >&2
  exit 1
fi

echo "[install] installing scripts to ${DEST_SBIN}"
install -m 0755 -o root -g wheel freebsd/health_snapshot.sh "${DEST_SBIN}/health_snapshot.sh"
install -m 0755 -o root -g wheel freebsd/health_analyze.sh  "${DEST_SBIN}/health_analyze.sh"

echo "[install] installing prompt to ${DEST_PROMPT}"
mkdir -p "${DEST_PROMPT_DIR}"
install -m 0644 -o root -g wheel freebsd/freebsd_health_prompt.txt "${DEST_PROMPT}"

echo "[install] ensuring log dir ${LOGDIR} exists with group access for ${USER_NAME}:${GROUP_NAME}"
mkdir -p "${LOGDIR}"
chown "root:${GROUP_NAME}" "${LOGDIR}"
chmod 0770 "${LOGDIR}"

echo "[install] done"
echo "Try:"
echo "  sudo ${DEST_SBIN}/health_snapshot.sh"
echo "  sudo ${DEST_SBIN}/health_analyze.sh"
