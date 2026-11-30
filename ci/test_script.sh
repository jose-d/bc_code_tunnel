#!/usr/bin/env bash
# Behaviour tests for template/script.sh, run with fake `code`, `ttyd` and
# `squeue` commands and a throw-away $HOME. No Slurm, VS Code or network needed.
#
# Usage: ci/test_script.sh            (from the repository root)
# Needs: bash, ripgrep (rg), flock, setsid, timeout.

set -o errexit -o nounset -o pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_TMP="${TMPDIR:-/tmp}"
HOST_SLUG="$(printf '%s' "$(hostname -s)" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9-' '-')"
FAILURES=0
TESTS=0

# ---------------------------------------------------------------- helpers ---

fail() {
  echo "    FAIL: $*"
  FAILURES=$((FAILURES + 1))
}

check() { # check <description> <command...>
  local what="$1"
  shift
  if "$@"; then
    echo "    ok:   $what"
  else
    fail "$what"
  fi
}

# Create a fresh sandbox and the fake commands in $W/bin.
setup() {
  W="$(mktemp -d -p "$BASE_TMP")"
  export HOME="$W/home" TMPDIR="$W/tmp"
  mkdir -p "$HOME" "$TMPDIR" "$W/bin" "$W/stage"
  cp -r "$REPO/template/." "$W/stage/"
  : >"$W/code.calls"
  : >"$W/squeue.out"

  # Fake VS Code CLI.
  #  - `code tunnel unregister --cli-data-dir D`: records the call; if D/expired
  #    exists it behaves like an expired login (prints a device-login prompt
  #    and waits), otherwise it succeeds.
  #  - `code tunnel ... --name N --cli-data-dir D`: if D/token.json exists the
  #    tunnel comes up at once; otherwise it prints a device-login prompt, then
  #    "logs in" (writes D/token.json) and comes up. Then it runs until killed.
  cat >"$W/bin/code" <<EOF
#!/usr/bin/env bash
calls="$W/code.calls"
args=("\$@")
data=""
name=""
for ((i = 0; i < \${#args[@]}; i++)); do
  case "\${args[i]}" in
    --cli-data-dir) data="\${args[i+1]}" ;;
    --name) name="\${args[i+1]}" ;;
  esac
done
if [ "\${2:-}" = "unregister" ]; then
  echo "unregister \$data" >>"\$calls"
  if [ -e "\$data/expired" ]; then
    echo "To grant access to the server, please log into https://github.com/login/device and use code EXPI-RED0"
    sleep 60
    exit 1
  fi
  exit 0
fi
echo "tunnel \$name \$data" >>"\$calls"
if [ ! -s "\$data/token.json" ]; then
  echo "To grant access to the server, please log into https://github.com/login/device and use code TEST-CODE"
  sleep 1
  echo "token-\$(hostname -s)" >"\$data/token.json"
fi
echo "[\$(date '+%F %T')] info Creating tunnel with the name: \$name"
exec sleep 300
EOF

  # Fake ttyd: the status page is not tested here.
  printf '#!/usr/bin/env bash\nexec sleep 300\n' >"$W/bin/ttyd"

  # Fake squeue: prints $W/squeue.out (one job id per line), or fails if
  # $W/squeue.fail exists.
  cat >"$W/bin/squeue" <<EOF
#!/usr/bin/env bash
[ -e "$W/squeue.fail" ] && exit 1
cat "$W/squeue.out"
EOF
  # The status helper needs ripgrep. CI installs it; for a local run without
  # it, use a grep stand-in (only `rg -q <pattern> <file>` is used).
  if ! type -P rg >/dev/null; then
    printf '#!/usr/bin/env bash\n[ "$1" = "-q" ] && shift\nexec grep -qE "$@"\n' >"$W/bin/rg"
  fi
  chmod +x "$W/bin/"*
}

# Start script.sh as a Slurm job would: <user> <job id>.
start() {
  export USER="$1" SLURM_JOB_ID="$2" SLURM_CLUSTER_NAME="phoebe"
  HOST="$(hostname -f)"
  export OOD_STAGED_ROOT="$W/stage" PORT=12345 HOST
  export OOD_CODE_PATH_OVERRIDE="$W/bin/code" OOD_TTYD_PATH_OVERRIDE="$W/bin/ttyd"
  PATH="$W/bin:$PATH" setsid bash "$W/stage/script.sh" >"$W/script.out" 2>&1 &
  PID=$!
}

# Wait until the status file says tunnel_ready (max 20 s).
wait_ready() {
  local i
  for ((i = 0; i < 40; i++)); do
    grep -q 'status: tunnel_ready' "$W/stage/tunnel-info.yml" 2>/dev/null && return 0
    sleep 0.5
  done
  echo "    (script output:)"
  sed 's/^/      /' "$W/script.out" "$TMPDIR/code-tunnel.log" 2>/dev/null | tail -20
  return 1
}

# Wait until a condition holds (max 20 s): wait_for <command...>
wait_for() {
  local i
  for ((i = 0; i < 40; i++)); do
    "$@" && return 0
    sleep 0.5
  done
  return 1
}

stop() {
  kill -TERM -- "-$PID" 2>/dev/null || true
  wait "$PID" 2>/dev/null || true
  # Let the fake commands of this sandbox go away before deleting it.
  pkill -f "$W/" 2>/dev/null || true
  rm -rf "$W"
}

info() { grep -E "^$1:" "$W/stage/tunnel-info.yml" | sed -E "s/^$1: \"?([^\"]*)\"?$/\1/"; }
log_has() { grep -qE "$1" "$TMPDIR/code-tunnel.log"; }
mkcache() { # mkcache <job id> <files...>: a per-job CLI data dir
  local d="$HOME/.local/cache/$1"
  shift
  mkdir -p "$d"
  local f
  for f in "$@"; do
    case "$f" in
      marker=*) echo "${f#marker=}" >"$d/.ood-slurm-cluster" ;;
      *) : >"$d/$f" ;;
    esac
  done
}

test_case() {
  TESTS=$((TESTS + 1))
  echo "* $1"
}

# ------------------------------------------------------------------ tests ---

test_case "first session gets the default tunnel and its login is saved for this node"
setup
start alice 1001
if wait_ready; then
  check "mode is default" [ "$(info mode)" = "default" ]
  check "name is alice-phoebe" [ "$(info tunnel_name)" = "alice-phoebe" ]
  check "slot owned by job 1001" [ "$(cat "$HOME/.local/share/ood-code-tunnel/phoebe.job")" = "1001" ]
  check "data dir is the default one" grep -q " $HOME/.local/share/ood-code-tunnel/phoebe$" "$W/code.calls"
  check "token saved as phoebe-tokens/$HOST_SLUG.json" \
    wait_for test -s "$HOME/.local/share/ood-code-tunnel/phoebe-tokens/$HOST_SLUG.json"
  check "token cache is private (0600)" \
    [ "$(stat -c %a "$HOME/.local/share/ood-code-tunnel/phoebe-tokens/$HOST_SLUG.json")" = "600" ]
else
  fail "tunnel did not become ready"
fi
stop

test_case "later session on the same node reuses the saved login (no device login)"
setup
mkdir -p "$HOME/.local/share/ood-code-tunnel/phoebe" "$HOME/.local/share/ood-code-tunnel/phoebe-tokens"
echo "token-of-this-node" >"$HOME/.local/share/ood-code-tunnel/phoebe-tokens/$HOST_SLUG.json"
echo "token-of-another-node" >"$HOME/.local/share/ood-code-tunnel/phoebe/token.json"
echo "1000" >"$HOME/.local/share/ood-code-tunnel/phoebe.job" # owner job ended
start alice 1002
if wait_ready; then
  check "mode is default" [ "$(info mode)" = "default" ]
  check "this node's token was put in place" \
    [ "$(cat "$HOME/.local/share/ood-code-tunnel/phoebe/token.json")" = "token-of-this-node" ]
  check "no device login was asked for" bash -c "! grep -q 'use code' '$TMPDIR/code-tunnel.log'"
  check "slot taken over from the ended job" [ "$(cat "$HOME/.local/share/ood-code-tunnel/phoebe.job")" = "1002" ]
else
  fail "tunnel did not become ready"
fi
stop

test_case "session while the default tunnel is in use gets a per-job tunnel"
setup
mkdir -p "$HOME/.local/share/ood-code-tunnel"
echo "2000" >"$HOME/.local/share/ood-code-tunnel/phoebe.job"
printf '2000\n2001\n' >"$W/squeue.out"
start alice 2001
if wait_ready; then
  check "mode is per-job" [ "$(info mode)" = "per-job" ]
  check "name is 2001-<host>" [ "$(info tunnel_name)" = "2001-$HOST_SLUG" ]
  check "data dir is ~/.local/cache/2001" test -d "$HOME/.local/cache/2001"
  check "cluster marker written" [ "$(cat "$HOME/.local/cache/2001/.ood-slurm-cluster")" = "phoebe" ]
  check "default slot still owned by 2000" [ "$(cat "$HOME/.local/share/ood-code-tunnel/phoebe.job")" = "2000" ]
else
  fail "tunnel did not become ready"
fi
stop

test_case "if squeue fails: per-job tunnel and no sweep"
setup
touch "$W/squeue.fail"
mkcache 3000 code_tunnel.json marker=phoebe
start alice 3001
if wait_ready; then
  check "mode is per-job" [ "$(info mode)" = "per-job" ]
  check "sweep skipped" wait_for log_has "squeue failed, not sweeping"
  check "old dir kept" test -d "$HOME/.local/cache/3000"
else
  fail "tunnel did not become ready"
fi
stop

test_case "startup sweep removes only ended per-job tunnels of this cluster"
setup
echo "4003" >"$W/squeue.out"
mkcache 4001 code_tunnel.json marker=phoebe       # ended, registered     -> unregister + remove
mkcache 4002 code_tunnel.json marker=koios        # other cluster         -> keep
mkcache 4003 code_tunnel.json marker=phoebe       # still active          -> keep
mkcache 4004 tunnel-stable.lock                   # ended, never logged in -> remove, no unregister
mkcache 4005 something-else                       # not a tunnel dir      -> keep
mkcache 4006 code_tunnel.json expired marker=phoebe # expired login       -> no prompt, remove
mkdir -p "$HOME/.local/cache/not-a-job"
start alice 4010
if wait_ready; then
  check "sweep finished" wait_for bash -c "[ ! -e '$HOME/.local/cache/4006' ]"
  check "4001 removed" test ! -e "$HOME/.local/cache/4001"
  check "4001 unregistered" grep -qx "unregister $HOME/.local/cache/4001" "$W/code.calls"
  check "4002 (other cluster) kept" test -d "$HOME/.local/cache/4002"
  check "4003 (active job) kept" test -d "$HOME/.local/cache/4003"
  check "4004 removed" test ! -e "$HOME/.local/cache/4004"
  check "4004 not unregistered" bash -c "! grep -q '/4004\$' '$W/code.calls'"
  check "4005 (not a tunnel dir) kept" test -d "$HOME/.local/cache/4005"
  check "non-numeric dir kept" test -d "$HOME/.local/cache/not-a-job"
  check "expired login reported" log_has "4006: saved login expired"
  check "expired login prompt kept out of the session log" bash -c "! grep -q 'EXPI-RED0' '$TMPDIR/code-tunnel.log'"
  check "status shows the tunnel's own state, not the sweep's" bash -c "! grep -q 'EXPI-RED0' '$W/stage/tunnel-info.yml'"
else
  fail "tunnel did not become ready"
fi
stop

test_case "long user names are shortened to a valid 20-character tunnel name"
setup
start Very.Long_UserName-For.Testing 5001
if wait_ready; then
  name="$(info tunnel_name)"
  check "name '$name' is at most 20 characters" [ "${#name}" -le 20 ]
  check "name keeps the -phoebe suffix" [ "${name%-phoebe}" != "$name" ]
  check "name uses only [a-z0-9-]" bash -c "[[ '$name' =~ ^[a-z0-9-]+$ ]]"
else
  fail "tunnel did not become ready"
fi
stop

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "All $TESTS test cases passed."
else
  echo "$FAILURES check(s) failed in $TESTS test cases."
  exit 1
fi
