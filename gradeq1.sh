#!/usr/bin/env bash
set -uo pipefail

CONTAINER="acme-demo-html"
EXPECTED_IMAGE="oci-registry:5000/nginx:latest"
HOST_DIR="/home/desktop/workspace/acme-demo-html"
CTR_DIR="/usr/share/nginx/html"
HOST_PORT="8001"; CTR_PORT="80"
URL="http://localhost:${HOST_PORT}"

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

section "Bind mount"
if (( EXISTS )); then
  MOUNTS=$(podman inspect --format '{{range .Mounts}}{{.Type}}|{{.Source}}|{{.Destination}};{{end}}' "$CONTAINER" 2>/dev/null || echo '')
  if echo "$MOUNTS" | grep -q "bind|${HOST_DIR}|${CTR_DIR}"; then
    pass "Bind mount ${HOST_DIR} -> ${CTR_DIR}"
  else
    fail "Bind mount not found. Got: $MOUNTS"
  fi
else
  fail "Skipping mount check"
fi

section "HTTP reachable at $URL"
HTTP_OK=0
if curl -fsS --max-time 5 "$URL" >/dev/null 2>&1; then
  pass "GET $URL returned 200"; HTTP_OK=1
else
  fail "GET $URL failed"
fi

section "Served content == host index.html"
if (( HTTP_OK )) && [[ -f "${HOST_DIR}/index.html" ]]; then
  if diff -q <(curl -fsS --max-time 5 "$URL" 2>/dev/null) "${HOST_DIR}/index.html" >/dev/null 2>&1; then
    pass "Byte-for-byte match"
  else
    fail "Mismatch"
  fi
elif (( HTTP_OK )); then
  fail "Host file missing"
fi

section "Live update (no restart)"
if (( HTTP_OK )) && [[ -f "${HOST_DIR}/index.html" ]]; then
  BACKUP=$(mktemp); cp "${HOST_DIR}/index.html" "$BACKUP"
  restore(){ cp "$BACKUP" "${HOST_DIR}/index.html" 2>/dev/null || true; rm -f "$BACKUP"; }
  trap restore EXIT
  MARKER="grader-live-$(date +%s)-${RANDOM}${RANDOM}"
  if echo "$MARKER" > "${HOST_DIR}/index.html"; then
    sleep 1
    if curl -fsS --max-time 5 "$URL" 2>/dev/null | grep -q "$MARKER"; then
      pass "Live changes reflected"
    else
      fail "Changes NOT reflected"
    fi
    restore; trap - EXIT
  else
    fail "Cannot write to host index.html"
  fi
else
  fail "Skipping live-update test"
fi

section "Content sanity"
if [[ -f "${HOST_DIR}/index.html" ]]; then
  if grep -q "Welcome in Podman" "${HOST_DIR}/index.html"; then
    info "Contains 'Welcome in Podman'"
  else
    info "Content changed (expected after testing)"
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
