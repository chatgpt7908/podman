#!/usr/bin/env bash
# gradeq5.sh — grades Q5 (multi-container WordPress stack). Non-destructive.
set -uo pipefail

NET="acme-wp"
VOL_B="acme-wp-backend"; VOL_A="acme-wp-app"
C_B="acme-wp-backend"; C_A="acme-wp-app"; C_F="acme-wp-frontend"
IMG_B="oci-registry:5000/acme:wp-backend"
IMG_A="oci-registry:5000/acme:wp-app"
IMG_F="oci-registry:5000/acme:wp-frontend"
URL="http://localhost:8003"
ACME_MSG="Welcome to ACME Corporation"
HELLO_MSG="Hello world"

PASS=0; FAIL=0; WARN=0
pass(){ printf '  \033[1;32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
fail(){ printf '  \033[1;31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn(){ printf '  \033[1;33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }
info(){ printf '  \033[1;36m[INFO]\033[0m %s\n' "$*"; }
section(){ printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

command -v podman >/dev/null || { echo "podman not found"; exit 2; }

# Case-insensitive substring without pipes (avoids SIGPIPE under pipefail)
has_ci(){ [[ "${1,,}" == *"${2,,}"* ]]; }

# ---------------------------------------------------------------- network
section "Network"
podman network exists "$NET" 2>/dev/null \
  && pass "network $NET exists" || fail "network $NET missing"

# ---------------------------------------------------------------- volumes
section "Volumes"
podman volume exists "$VOL_B" 2>/dev/null \
  && pass "volume $VOL_B exists" || fail "volume $VOL_B missing"
podman volume exists "$VOL_A" 2>/dev/null \
  && pass "volume $VOL_A exists" || fail "volume $VOL_A missing"

# ---------------------------------------------------------------- containers
check_container() {
  local NAME="$1" IMG="$2" SRC="$3" DST="$4" NEEDPORT="${5:-}"
  section "Container $NAME"
  podman container exists "$NAME" 2>/dev/null || { fail "$NAME does not exist"; return; }
  pass "$NAME exists"

  local STATUS GOT_IMG MOUNTS NETS PB
  STATUS=$(podman inspect --format '{{.State.Status}}' "$NAME" 2>/dev/null || echo unknown)
  [[ "$STATUS" == "running" ]] && pass "running" || fail "status=$STATUS"

  GOT_IMG=$(podman inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || echo '')
  [[ "$GOT_IMG" == "$IMG" ]] && pass "image=$IMG" || fail "image=$GOT_IMG (expected $IMG)"

  MOUNTS=$(podman inspect --format '{{range .Mounts}}{{.Type}}|{{.Name}}|{{.Destination}};{{end}}' "$NAME" 2>/dev/null || echo '')
  [[ "$MOUNTS" == *"volume|${SRC}|${DST}"* ]] \
    && pass "volume $SRC -> $DST" || fail "volume mount wrong. Got: $MOUNTS"

  NETS=$(podman inspect --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}};{{end}}' "$NAME" 2>/dev/null || echo '')
  [[ "$NETS" == *"${NET}"* ]] \
    && pass "on network $NET" || fail "not on $NET (got: $NETS)"

  if [[ -n "$NEEDPORT" ]]; then
    PB=$(podman inspect --format '{{json .HostConfig.PortBindings}}' "$NAME" 2>/dev/null || echo '{}')
    if [[ "$PB" == *'"80/tcp"'* && "$PB" == *"\"${NEEDPORT}\""* ]]; then
      pass "port ${NEEDPORT} -> 80"
    else
      fail "port mapping wrong: $PB"
    fi
  fi
}

check_container "$C_B" "$IMG_B" "$VOL_B" "/var/lib/mysql"
check_container "$C_A" "$IMG_A" "$VOL_A" "/var/www/html"
check_container "$C_F" "$IMG_F" "$VOL_A" "/var/www/html" "8003"

# ---------------------------------------------------------------- HTTP
section "HTTP reachable at $URL"
HTTP_OK=0
for i in $(seq 1 60); do
  curl -fsS --max-time 5 "$URL" >/dev/null 2>&1 && { HTTP_OK=1; break; }
  sleep 2
done

if (( HTTP_OK )); then
  pass "GET $URL returned 200"
  BODY=$(curl -fsSL --max-time 15 "$URL" 2>/dev/null || true)

  if has_ci "$BODY" "$ACME_MSG"; then
    pass "page shows '$ACME_MSG'"
  else
    fail "missing ACME title"
    SNIP="${BODY:0:300}"; SNIP="${SNIP//$'\n'/ }"
    info "Body: ${#BODY} bytes — ${SNIP}"
    has_ci "$BODY" "install.php" && \
      info "page redirects to WordPress installer — WP install incomplete"
    has_ci "$BODY" "database connection" && \
      info "page shows 'Error establishing a database connection' — check backend creds"
  fi

  HW=0
  has_ci "$BODY" "$HELLO_MSG" && HW=1
  if (( ! HW )); then
    for P in "/?p=1" "/hello-world/" "/index.php/hello-world/"; do
      B=$(curl -fsSL --max-time 10 "${URL}${P}" 2>/dev/null || true)
      has_ci "$B" "$HELLO_MSG" && { HW=1; break; }
    done
  fi
  (( HW )) && pass "post '$HELLO_MSG!' reachable" \
           || warn "'$HELLO_MSG!' not found (homepage, /?p=1, /hello-world/)"
else
  fail "GET $URL failed after 120s"
  info "Diagnose:"
  info "  podman logs --tail 50 $C_A"
  info "  podman logs --tail 50 $C_F"
  info "  podman logs --tail 30 $C_B"
fi

# ---------------------------------------------------------------- persistence
section "Persistence"
for N in "$C_B" "$C_A" "$C_F"; do
  podman container exists "$N" 2>/dev/null \
    && pass "container $N persists" || fail "container $N missing"
done
podman network exists "$NET" 2>/dev/null \
  && pass "network $NET persists" || fail "network $NET missing"
podman volume exists "$VOL_B" 2>/dev/null \
  && pass "volume $VOL_B persists" || fail "volume $VOL_B missing"
podman volume exists "$VOL_A" 2>/dev/null \
  && pass "volume $VOL_A persists" || fail "volume $VOL_A missing"

# ---------------------------------------------------------------- summary
TOTAL=$((PASS+FAIL))
printf '\n\033[1m================ RESULT ================\033[0m\n'
printf '  PASS: %d   FAIL: %d   WARN: %d\n  Score: %d/%d\n' "$PASS" "$FAIL" "$WARN" "$PASS" "$TOTAL"
printf '\033[1m========================================\033[0m\n'
(( FAIL > 0 )) && exit 1
exit 0
