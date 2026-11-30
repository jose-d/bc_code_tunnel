#!/usr/bin/env bash

set -o errexit -o nounset -o pipefail

echo "TIMING - Starting main script at: $(date)"

if type module >/dev/null 2>&1; then
  module -q reset || true
fi

source "$OOD_STAGED_ROOT/ttyd.sh"

CODE_PATH="${OOD_CODE_PATH_OVERRIDE:-$(command -v code)}"
if [ -z "$CODE_PATH" ]; then
  echo "code not found in PATH"
  exit 12
fi

cd "$HOME" || exit 7

OOD_CODE_TUNNEL_NAME="${SLURM_JOB_ID}-$(hostname -s)"
OOD_CODE_TUNNEL_LOG="${TMPDIR}/code-tunnel.log"
OOD_CODE_TUNNEL_CACHE_ROOT="${HOME}/.local/cache"
OOD_CODE_TUNNEL_DATA_DIR="${OOD_CODE_TUNNEL_CACHE_ROOT}/${SLURM_JOB_ID}"
OOD_CODE_TUNNEL_INFO="${OOD_STAGED_ROOT}/tunnel-info.yml"
OOD_CODE_TUNNEL_CLUSTER_MARKER=".ood-slurm-cluster"
mkdir -p "$OOD_CODE_TUNNEL_DATA_DIR"
printf '%s\n' "${SLURM_CLUSTER_NAME:-}" >"${OOD_CODE_TUNNEL_DATA_DIR}/${OOD_CODE_TUNNEL_CLUSTER_MARKER}"

export OOD_CODE_TUNNEL_NAME OOD_CODE_TUNNEL_LOG OOD_CODE_TUNNEL_DATA_DIR OOD_CODE_TUNNEL_INFO

OOD_UPDATE_TUNNEL_INFO_PID=""
OOD_CLEANED_UP=0

cleanup_tunnel() {
  if [ "$OOD_CLEANED_UP" -eq 1 ]; then
    return
  fi
  OOD_CLEANED_UP=1

  {
    printf '[%s] cleaning up VS Code tunnel\n' "$(date '+%F %T')"

    if [ -n "${OOD_UPDATE_TUNNEL_INFO_PID}" ] && kill -0 "${OOD_UPDATE_TUNNEL_INFO_PID}" 2>/dev/null; then
      kill "${OOD_UPDATE_TUNNEL_INFO_PID}" 2>/dev/null || true
      wait "${OOD_UPDATE_TUNNEL_INFO_PID}" 2>/dev/null || true
    fi

    if [ -n "${OOD_CODE_TUNNEL_PID:-}" ] && kill -0 "${OOD_CODE_TUNNEL_PID}" 2>/dev/null; then
      kill "${OOD_CODE_TUNNEL_PID}" 2>/dev/null || true
      wait "${OOD_CODE_TUNNEL_PID}" 2>/dev/null || true
    fi

    "$CODE_PATH" tunnel unregister \
      --cli-data-dir "$OOD_CODE_TUNNEL_DATA_DIR" || true

    printf '[%s] cleanup finished\n' "$(date '+%F %T')"
  } >>"$OOD_CODE_TUNNEL_LOG" 2>&1
}

trap cleanup_tunnel EXIT INT TERM HUP

# Unregister and delete tunnels left behind by earlier sessions of this user.
#
# The exit trap above is best effort only: when Slurm ends the job (scancel or
# time limit), the Open OnDemand job wrapper exits on SIGTERM, which ends the
# job and kills this script's cleanup before `code tunnel unregister` finishes.
# Leftovers are therefore removed here, at the start of the next session, when
# nothing is about to kill us.
#
# A directory is swept only if all of these hold:
#   - it is ${OOD_CODE_TUNNEL_CACHE_ROOT}/<numeric job id> and holds VS Code CLI
#     tunnel data (code_tunnel.json or tunnel-stable.lock) or our cluster marker
#   - it is not this job, and that job id is not an active job of this user
#   - its cluster marker (if any) names this Slurm cluster
# If squeue fails, nothing is swept.
# Unregister the tunnel kept in data dir $1 (of ended job $2) without ever
# prompting. If its saved token has expired, `code tunnel unregister` asks for a
# new device login; that prompt must not reach the session log (the status view
# shows the last login code in it), so the output goes to a private temp file
# and the command is stopped as soon as it asks for a login, or after 30 s.
unregister_stale_tunnel() {
  local dir="$1" jid="$2" out pid i result="timed out"
  out="$(mktemp -p "$TMPDIR" unregister.XXXXXX)"
  "$CODE_PATH" tunnel unregister --cli-data-dir "$dir" </dev/null >"$out" 2>&1 &
  pid=$!
  for ((i = 0; i < 30; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      if wait "$pid"; then result="unregistered"; else result="unregister failed"; fi
      break
    fi
    if grep -qiE "log into|devicelogin|/login/device" "$out"; then
      result="saved login expired, not unregistered (remove it in VS Code if listed)"
      break
    fi
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -f -- "$out"
  printf '[%s] sweep: tunnel of ended job %s: %s\n' "$(date '+%F %T')" "$jid" "$result"
}

sweep_stale_tunnels() {
  local active dir jid cluster
  if ! active="$(squeue -h -u "$USER" -o '%i' 2>/dev/null)"; then
    printf '[%s] sweep: squeue failed, not sweeping old tunnels\n' "$(date '+%F %T')"
    return 0
  fi
  for dir in "$OOD_CODE_TUNNEL_CACHE_ROOT"/*/; do
    dir="${dir%/}"
    jid="${dir##*/}"
    [[ "$jid" =~ ^[0-9]+$ ]] || continue
    [ -f "$dir/code_tunnel.json" ] || [ -f "$dir/tunnel-stable.lock" ] ||
      [ -f "$dir/$OOD_CODE_TUNNEL_CLUSTER_MARKER" ] || continue
    [ "$jid" = "$SLURM_JOB_ID" ] && continue
    grep -qx -- "$jid" <<<"$active" && continue
    if [ -f "$dir/$OOD_CODE_TUNNEL_CLUSTER_MARKER" ]; then
      cluster="$(head -n 1 "$dir/$OOD_CODE_TUNNEL_CLUSTER_MARKER")"
      [ -n "$cluster" ] && [ "$cluster" != "${SLURM_CLUSTER_NAME:-}" ] && continue
    fi
    if [ -f "$dir/code_tunnel.json" ]; then
      unregister_stale_tunnel "$dir" "$jid"
    fi
    rm -rf -- "$dir" && printf '[%s] sweep: removed %s\n' "$(date '+%F %T')" "$dir"
  done
}

cat >"$OOD_CODE_TUNNEL_INFO" <<EOF
status: starting
tunnel_name: "${OOD_CODE_TUNNEL_NAME}"
EOF

cat >"$OOD_CODE_TUNNEL_LOG" <<EOF
[$(date '+%F %T')] VS Code tunnel session starting
Slurm job: ${SLURM_JOB_ID}
Host: $(hostname -f)
Tunnel name: ${OOD_CODE_TUNNEL_NAME}
CLI data dir: ${OOD_CODE_TUNNEL_DATA_DIR}

The log below may show a device-login URL and short code.
Complete that login in your browser, then connect from local VS Code:
Remote Explorer -> Tunnels -> ${OOD_CODE_TUNNEL_NAME}

EOF

sweep_stale_tunnels >>"$OOD_CODE_TUNNEL_LOG" 2>&1 &

"$CODE_PATH" tunnel \
  --accept-server-license-terms \
  --name "$OOD_CODE_TUNNEL_NAME" \
  --cli-data-dir "$OOD_CODE_TUNNEL_DATA_DIR" \
  >>"$OOD_CODE_TUNNEL_LOG" 2>&1 &
OOD_CODE_TUNNEL_PID="$!"
export OOD_CODE_TUNNEL_PID

"$OOD_STAGED_ROOT/bin/update-tunnel-info.sh" &
OOD_UPDATE_TUNNEL_INFO_PID="$!"
export OOD_UPDATE_TUNNEL_INFO_PID

echo "TIMING - Starting ttyd at: $(date)"

"${OOD_TTYD_PATH_OVERRIDE:-ttyd}" \
  -p "${PORT}" \
  -b "/node/${HOST}/${PORT}" \
  "$OOD_STAGED_ROOT/bin/status-tail.sh"
