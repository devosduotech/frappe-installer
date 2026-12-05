#!/usr/bin/env bash
# Run only in a disposable Ubuntu container with fail2ban and python3-systemd.
# Exercises real Fail2ban client/server, not systemd or firewall enforcement.
# shellcheck disable=SC1091,SC2034
set -Eeuo pipefail
[[ -f /.dockerenv && $EUID == 0 ]] || { echo 'Use a disposable Docker container.' >&2; exit 2; }
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/install.sh"
work=$(mktemp -d)
LOG=$work/install.log
mkdir "$work/bin"
cat > "$work/bin/systemctl" <<'SH'
#!/bin/sh
# Simulated Type=simple activation: active before the server binds its socket.
[ "$*" = 'is-active --quiet fail2ban' ]
SH
chmod +x "$work/bin/systemctl"
export PATH="$work/bin:$PATH"
[[ ! -e /etc/fail2ban/fail2ban.local && ! -e /etc/fail2ban/jail.d/osduo-test.local ]]
cat > /etc/fail2ban/fail2ban.local <<EOF
[Definition]
socket = $work/alternate.sock
pidfile = $work/fail2ban.pid
logtarget = STDOUT
dbfile = None
EOF
cat > /etc/fail2ban/jail.d/osduo-test.local <<'EOF'
[sshd]
enabled = true
backend = systemd
port = 2222,2223
banaction = nftables-multiport
maxretry = 6
EOF
fail2ban-client -t
(sleep 2; exec fail2ban-server -f -x) > "$work/server.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || :; wait "$server" 2>/dev/null || :' EXIT
FAIL2BAN_POLL_SECONDS=0.2
fail2ban_readiness 12 || { cat "$LOG" "$work/server.log"; exit 1; }
grep -E 'ready; attempts=([2-9]|[1-9][0-9]+);' "$LOG"
test -S "$work/alternate.sock"
fail2ban-client --version
fail2ban-client status sshd
