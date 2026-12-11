#!/usr/bin/env bash
set -uo pipefail

EXPECTED_IMAGE="oci-registry:5000/nginx:acme"
C1="acme-demo-runtime_1"
C2="acme-demo-runtime_2"
HOST_PORT="8080"; CTR_PORT="80"
URL="http://localhost:${HOST_PORT}"
VAL1="ACME_Container_1"
VAL2="ACME_Container_2"

PASS=0; FAIL=0; WARN=0
pass(){ printf '  \033[1;32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
fail(){ printf '  \033[1;31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn(){ printf '  \033[1;33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }
info(){ printf '  \033[1;36m[INFO]\033[0m %s\n' "$*"; }
section(){ printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

command -v podman >/dev/null || { echo "podman not found"; exit 2; }

check_container() {
  local NAME="$1" VAL="$2"
  section "$NAME"

  if ! podman container exists "$NAME" 2>/dev/null; then
    fail "$NAME does not exist"
    return
  fi
  pass "$NAME exists"

  local IMG STATUS PB ENV_JSON RUNNING=0
  IMG=$(podman inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || echo '')
  [[ "$IMG" == "$EXPECTED_IMAGE" ]] && pass "Image = $EXPECTED_IMAGE" || fail "Image = $IMG (expected $EXPECTED_IMAGE)"

  STATUS=$(podman inspect --format '{{.State.Status}}' "$NAME" 2>/dev/null || echo unknown)
  info "Status: $STATUS"
  [[ "$STATUS" == "running" ]] && RUNNING=1

  # Port mapping
  PB=$(podman inspect --format '{{json .HostConfig.PortBindings}}' "$NAME" 2>/dev/null || echo '{}')
  if echo "$PB" | grep -q "\"${CTR_PORT}/tcp\"" && echo "$PB" | grep -q "\"${HOST_PORT}\""; then
    pass "Port ${HOST_PORT} -> ${CTR_PORT}/tcp"
  else
    fail "Port mapping wrong: $PB"
  fi

  # Env vars (accept WELCOME_MESSAGE or WELCOME_MASSAGE — doc has both spellings)
  ENV_JSON=$(podman inspect --format '{{json .Config.Env}}' "$NAME" 2>/dev/null || echo '[]')
  if echo "$ENV_JSON" | grep -qE "\"WELCOME_MESSAGE=${VAL}\"|\"WELCOME_MASSAGE=${VAL}\""; then
    pass "Welcome env var set correctly ($VAL)"
  else
    fail "Welcome env var wrong. Env: $ENV_JSON"
  fi

  # Page content (only if running)
  if (( RUNNING )); then
    local body
    if ! body=$(curl -fsS --max-time 5 "$URL" 2>/dev/null); then
      fail "GET $URL failed while $NAME running"
    elif echo "$body" | grep -q "$VAL"; then
      pass "Page shows '$VAL'"
    else
      fail "Page does NOT show '$VAL'. Body: $(echo "$body" | tr -d '\n' | head -c 200)"
    fi
  fi
}

check_container "$C1" "$VAL1"
check_container "$C2" "$VAL2"

section "Concurrency sanity"
R1=$(podman inspect --format '{{.State.Status}}' "$C1" 2>/dev/null || echo missing)
R2=$(podman inspect --format '{{.State.Status}}' "$C2" 2>/dev/null || echo missing)
if [[ "$R1" == "running" && "$R2" == "running" ]]; then
  fail "Both running — port 8080 conflict should have prevented this"
elif [[ "$R1" == "running" || "$R2" == "running" ]]; then
  pass "Exactly one running (${C1}=${R1}, ${C2}=${R2})"
else
  warn "Neither running (${C1}=${R1}, ${C2}=${R2}) — start one to complete verification"
fi

section "Persistence"
[[ "$R1" != "missing" ]] && pass "$C1 exists" || fail "$C1 missing"
[[ "$R2" != "missing" ]] && pass "$C2 exists" || fail "$C2 missing"

TOTAL=$((PASS+FAIL))
printf '\n\033[1m================ RESULT ================\033[0m\n'
printf '  PASS: %d   FAIL: %d   WARN: %d\n  Score: %d/%d\n' "$PASS" "$FAIL" "$WARN" "$PASS" "$TOTAL"
printf '\033[1m========================================\033[0m\n'
(( FAIL > 0 )) && exit 1
exit 0
