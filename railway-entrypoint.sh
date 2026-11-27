#!/bin/sh
# Maps Railway onto 9Router and keeps the server running:
# - 9Router's dashboard has a Shutdown button (and an Update prompt that ends the same
#   way): the server exits cleanly. As a container's main process that ends the
#   deployment, and Railway doesn't restart a clean exit, so the service stays down
#   until someone redeploys (seen 2026-11-27). Here the server is a child process that
#   is started again whenever it exits, cleanly or not;
# - the Update prompt itself is switched off (railway-preload.cjs);
# - secrets that upstream leaves at a published default are generated once and kept on
#   the volume; an empty or default dashboard password is replaced with a generated one,
#   because 9Router refuses a remote login with its default password;
# - RESET_PASSWORD=true puts the dashboard password back to INITIAL_PASSWORD;
# - a malformed variable is logged and replaced with a working default, and if the
#   server keeps dying right after it starts, a notice page is served instead.
set -u
log() { echo "[railway] $*"; }

DATA="${DATA_DIR:-/app/data}"
export DATA_DIR="$DATA"
mkdir -p "$DATA"

PORT="${PORT:-20128}"
case "$PORT" in '' | *[!0-9]* | ??????*) log "PORT=$PORT is not a port number, using 20128"; PORT=20128 ;; esac
# The server runs as an unprivileged user, which can't open a port below 1024.
if [ "$PORT" -lt 1024 ] || [ "$PORT" -gt 65535 ]; then log "PORT=$PORT is outside 1024-65535, using 20128"; PORT=20128; fi
export PORT

# 9Router (Next.js) listens on $HOSTNAME. Docker sets HOSTNAME to the container's name
# when the image doesn't, and listening on that would make the service unreachable.
# "::" accepts IPv4 and IPv6, so other services in the project can reach it over
# Railway's private network (IPv6) as well as through the public domain.
case "${HOSTNAME:-}" in
  '' | 0.0.0.0 | '::' | '[::]') export HOSTNAME='::' ;;
  127.0.0.1 | localhost | ::1)
    log "HOSTNAME=$HOSTNAME would only accept connections from inside the container, using ::"
    export HOSTNAME='::' ;;
esac
export NODE_ENV=production

# The address people open. Used for single sign-on callbacks.
valid_url() { echo "$1" | grep -Eq '^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?(/.*)?$'; }
base="${BASE_URL:-}"
if ! valid_url "$base"; then
  [ -n "$base" ] && log "BASE_URL=$base is not a URL like https://router.example.com, working it out from the Railway domain"
  if [ -n "${RAILWAY_PUBLIC_DOMAIN:-}" ]; then base="https://$RAILWAY_PUBLIC_DOMAIN"; else base="http://localhost:$PORT"; fi
fi
export BASE_URL="${base%/}"
export NEXT_PUBLIC_BASE_URL="$BASE_URL"

# --- secrets -----------------------------------------------------------------------
random() { head -c 64 /dev/urandom | base64 | tr -dc 'a-km-zA-HJ-NP-Z2-9' | head -c "$1"; }
# Use the variable when it is set; otherwise a value generated once and kept on the volume.
kept() { # kept FILE LENGTH
  f="$DATA/$1"
  if [ ! -s "$f" ]; then ( umask 077; random "$2" > "$f" ); fi
  cat "$f"
}
# Upstream signs API keys with API_KEY_SECRET and falls back to a value published in
# its source when the variable is missing; the same goes for MACHINE_ID_SALT.
[ -n "${API_KEY_SECRET:-}" ] || export API_KEY_SECRET="$(kept .railway-api-key-secret 48)"
[ -n "${MACHINE_ID_SALT:-}" ] || export MACHINE_ID_SALT="$(kept .railway-machine-id-salt 32)"

# The dashboard password before you set your own. With none (or upstream's default,
# 123456) 9Router refuses to log anyone in from outside the machine it runs on.
case "${INITIAL_PASSWORD:-}" in
  '' | 123456)
    export INITIAL_PASSWORD="$(kept .railway-initial-password 24)"
    log "INITIAL_PASSWORD is empty or the default, so a generated one is in use: $INITIAL_PASSWORD"
    log "It works until you set your own password in the dashboard (Profile)." ;;
esac

# The volume is mounted owned by root; the server runs as the unprivileged node user.
chown -R node:node "$DATA" /app/data-home 2>/dev/null

# --- helpers -----------------------------------------------------------------------
# Put the dashboard password back to INITIAL_PASSWORD. 9Router allows this only from the
# machine itself, proven with a token derived from two files it keeps in the data folder.
reset_password() {
  n=0
  until wget -q -T 2 -O /dev/null "http://127.0.0.1:$PORT/api/health" 2>/dev/null; do
    n=$((n + 1)); [ "$n" -ge 90 ] && { log "RESET_PASSWORD: 9Router did not answer within 90 s, password not reset"; return 0; }
    sleep 1
  done
  # The two files appear on the first request that checks the token, so try twice.
  for try in 1 2; do
    out=$(su-exec node node -e '
      const fs = require("fs"), crypto = require("crypto"), d = process.env.DATA_DIR;
      let token = "none";
      try {
        const id = fs.readFileSync(d + "/machine-id", "utf8").trim();
        const secret = fs.readFileSync(d + "/auth/cli-secret", "utf8").trim();
        token = crypto.createHash("sha256").update(id + "9r-cli-auth" + secret).digest("hex").slice(0, 16);
      } catch {}
      fetch("http://127.0.0.1:" + process.env.PORT + "/api/auth/reset-password",
        { method: "POST", headers: { "x-9r-cli-token": token } })
        .then((r) => console.log(r.status)).catch(() => console.log("failed"));
    ' 2>/dev/null)
    if [ "$out" = 200 ]; then
      log "RESET_PASSWORD: the dashboard password is INITIAL_PASSWORD again. Remove the RESET_PASSWORD variable now, or it is reset on every start."
      return 0
    fi
    sleep 2
  done
  log "RESET_PASSWORD: could not reset the password (answer: $out)"
}

# Keeps the service and its healthcheck up while saying what is wrong.
notice() {
  log "showing a notice page until the problem is fixed"
  # NODE_OPTIONS is cleared: a bad value there is one way the server ends up here.
  NODE_OPTIONS= NOTICE_REASON="$1" exec su-exec node node -e '
    const page = `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>9Router is not running</title>
<body style="font:16px/1.5 system-ui,sans-serif;max-width:40em;margin:4em auto;padding:0 1em">
<h1>9Router is not running</h1>
<p>The server stopped right after starting, several times in a row (${process.env.NOTICE_REASON}).
Open this service&#39;s <b>Deploy Logs</b> on Railway: the lines above "[railway] showing a notice page"
say what went wrong. Fix it, then redeploy. Your providers, keys and settings on the volume are untouched.</p>
</body>`;
    require("http").createServer((req, res) => {
      if (req.url.split("?")[0] === "/api/health") { res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ ok: false, notice: true })); return; }
      res.writeHead(503, { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" }); res.end(page);
    }).listen(Number(process.env.PORT), "::");
    process.on("SIGTERM", () => process.exit(0));
  '
}

# --- run ---------------------------------------------------------------------------
pid=
stopping=
trap 'stopping=1; [ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null' TERM INT

quick=0
first=1
while :; do
  started=$(date +%s)
  su-exec node node --require /opt/railway/preload.cjs custom-server.js &
  pid=$!
  if [ -n "$first" ]; then
    first=
    case "${RESET_PASSWORD:-}" in true | TRUE | True | 1 | yes) reset_password & ;; esac
  fi
  wait "$pid"; rc=$?
  # wait returns early when the trap fires; wait again for the real exit status.
  while kill -0 "$pid" 2>/dev/null; do wait "$pid"; rc=$?; done
  [ -n "$stopping" ] && exit 0

  ran=$(( $(date +%s) - started ))
  if [ "$rc" -eq 0 ]; then
    log "9Router was shut down from its dashboard. On Railway that restarts it: to stop the service, remove the deployment; to update, apply the template update Railway offers."
  else
    log "9Router stopped with exit code $rc after ${ran} s; starting it again."
  fi
  # Only failures count: shutting down from the dashboard several times is not a fault.
  if [ "$rc" -ne 0 ] && [ "$ran" -lt 20 ]; then quick=$((quick + 1)); else quick=0; fi
  [ "$quick" -ge 5 ] && notice "last exit code $rc"
  sleep 2 & wait $! 2>/dev/null
  [ -n "$stopping" ] && exit 0
done
