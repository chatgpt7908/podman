#!/usr/bin/env bash
set -uo pipefail

CONTAINER="acme-demo-nginx"
EXPECTED_IMAGE="oci-registry:5000/nginx:latest"
HOST_PORT="8002"; CTR_PORT="80"
URL="http://localhost:${HOST_PORT}"
EXPECTED_MSG="Welcome to ACME Corporation"

PASS=0; FAIL=0; WARN=0
pass(){ printf '  \033[1;32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
fail(){ printf '  \033[1;31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn(){ printf '  \033[1;33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }
info(){ printf '  \033[1;36m[INFO]\033[0m %s\n' "$*"; }
section(){ printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

command -v podman >/dev/null || { echo "podman not found"; exit 2; }

section "Container existence"
if podman container exists "$CONTAINER" 2>/dev/null; then
  pass "Container '$CONTAINER' exists"; EXISTS=1
else
  fail "Container '$CONTAINER' does not exist"; EXISTS=0
fi

section "Container state"
if (( EXISTS )); then
  STATUS=$(podman inspect --format '{{.State.Status}}' "$CONTAINER" 2>/dev/null || echo unknown)
  [[ "$STATUS" == "running" ]] && pass "Running (status=$STATUS)" || fail "Not running (status=$STATUS)"
  PID=$(podman inspect --format '{{.State.Pid}}' "$CONTAINER" 2>/dev/null || echo 0)
  [[ "$PID" =~ ^[1-9][0-9]*$ ]] && pass "Live PID ($PID) — detached" || fail "No live PID"
else
  fail "Skipping state checks"
fi

section "Image"
if (( EXISTS )); then
  IMG=$(podman inspect --format '{{.Config.Image}}' "$CONTAINER" 2>/dev/null || echo '')
  [[ "$IMG" == "$EXPECTED_IMAGE" ]] && pass "Image is '$EXPECTED_IMAGE'" || fail "Image is '$IMG'"
else
  fail "Skipping image check"
fi

section "Port mapping ${CTR_PORT} -> ${HOST_PORT}"
if (( EXISTS )); then
  PB=$(podman inspect --format '{{json .HostConfig.PortBindings}}' "$CONTAINER" 2>/dev/null || echo '{}')
  if echo "$PB" | grep -q "\"${CTR_PORT}/tcp\"" && echo "$PB" | grep -q "\"${HOST_PORT}\""; then
    pass "Host ${HOST_PORT} -> container ${CTR_PORT}/tcp"
  else
    fail "Port binding wrong: $PB"
  fi
else
  fail "Skipping port check"
fi

section "No bind mount (files must be copied)"
if (( EXISTS )); then
  MOUNTS=$(podman inspect --format '{{range .Mounts}}{{.Type}}|{{.Source}}|{{.Destination}};{{end}}' "$CONTAINER" 2>/dev/null || echo '')
  if [[ -z "$MOUNTS" ]]; then
    pass "No bind mounts (copy-based setup)"
  else
    warn "Mounts present: $MOUNTS (Q2 expects copies)"
  fi
fi

section "Web content at /html/index.html"
if (( EXISTS )); then
  if podman exec "$CONTAINER" test -f /html/index.html 2>/dev/null; then
    pass "/html/index.html exists"
    if podman exec "$CONTAINER" grep -q "$EXPECTED_MSG" /html/index.html 2>/dev/null; then
      pass "Contains '${EXPECTED_MSG}'"
    else
      fail "Missing '${EXPECTED_MSG}'"
    fi
  else
    fail "/html/index.html missing (try: podman cp <src>/html/. acme-demo-nginx:/html)"
  fi
fi

section "Config at /etc/nginx/conf.d/default.conf"
if (( EXISTS )); then
  if podman exec "$CONTAINER" test -f /etc/nginx/conf.d/default.conf 2>/dev/null; then
    pass "default.conf exists"
    if podman exec "$CONTAINER" grep -qE 'root[[:space:]]+/html' /etc/nginx/conf.d/default.conf 2>/dev/null; then
      pass "root points to /html"
    else
      fail "default.conf missing 'root /html'"
    fi
  else
    fail "default.conf missing"
  fi
fi

section "HTTP at $URL"
HTTP_OK=0
if curl -fsS --max-time 5 "$URL" >/dev/null 2>&1; then
  pass "GET $URL returned 200"; HTTP_OK=1
else
  fail "GET $URL failed"
fi

section "Served content"
if (( HTTP_OK )); then
  BODY=$(curl -fsS --max-time 5 "$URL" 2>/dev/null || true)
  if echo "$BODY" | grep -q "$EXPECTED_MSG"; then
    pass "Page shows '${EXPECTED_MSG}'"
  else
    fail "Page does NOT show '${EXPECTED_MSG}' — reload not applied?"
    info "Body: $(echo "$BODY" | tr -d '\n' | head -c 200)"
  fi
fi

section "Persistence"
if podman container exists "$CONTAINER" 2>/dev/null && \
   [[ "$(podman inspect --format '{{.State.Status}}' "$CONTAINER" 2>/dev/null)" == "running" ]]; then
  pass "Container persists"
else
  fail "Container not running after grading"
fi

TOTAL=$((PASS+FAIL))
printf '\n\033[1m================ RESULT ================\033[0m\n'
printf '  PASS: %d   FAIL: %d   WARN: %d\n  Score: %d/%d\n' "$PASS" "$FAIL" "$WARN" "$PASS" "$TOTAL"
printf '\033[1m========================================\033[0m\n'
(( FAIL > 0 )) && exit 1
exit 0
