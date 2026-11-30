#!/usr/bin/env bash

set -o errexit -o nounset -o pipefail

log_file="${OOD_CODE_TUNNEL_LOG:?}"
tunnel_name="${OOD_CODE_TUNNEL_NAME:?}"
tunnel_pid="${OOD_CODE_TUNNEL_PID:?}"

cat <<EOF
VS Code Tunnel status viewer
============================

This page is read-only.

Tunnel name: ${tunnel_name} (${OOD_CODE_TUNNEL_MODE:-per-job} tunnel)
Host: $(hostname -f)
Slurm job: ${SLURM_JOB_ID}

What to do:
1. If a device-login URL and code appear below, complete that login in your browser.
   (Your default tunnel keeps its login, so later sessions usually skip this.)
2. Wait until the log shows the tunnel is ready.
3. Open local VS Code and attach from Remote Explorer -> Tunnels.

EOF

tail --pid="$tunnel_pid" -n +1 -F "$log_file" || true

printf '\n[%s] tunnel process is no longer running\n' "$(date '+%F %T')"
sleep infinity
