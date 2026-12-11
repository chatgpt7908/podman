#!/usr/bin/env bash
set -uo pipefail

WORKDIR="/home/desktop/workspace/acme-db"
CF1="${WORKDIR}/Containerfile.acme-db"
CF2="${WORKDIR}/Containerfile.acme-db-exporter"
IMG1="acme-db:latest"
IMG2="acme-db-exporter:latest"
REG="acmeregistry:5000"

PASS=0; FAIL=0; WARN=0
pass(){ printf '  \033[1;32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS+1)); }
fail(){ printf '  \033[1;31m[FAIL]\033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }
warn(){ printf '  \033[1;33m[WARN]\033[0m %s\n' "$*"; WARN=$((WARN+1)); }
info(){ printf '  \033[1;36m[INFO]\033[0m %s\n' "$*"; }
section(){ printf '\n\033[1m== %s ==\033[0m\n' "$*"; }

command -v podman >/dev/null || { echo "podman not found"; exit 2; }

section "Containerfile.acme-db"
if [[ ! -f "$CF1" ]]; then fail "$CF1 missing"
else
  pass "$CF1 exists"
  grep -qiE '^[[:space:]]*FROM[[:space:]]+mariadb:latest' "$CF1" && pass "FROM mariadb:latest" || fail "missing FROM"
  grep -qE '^[[:space:]]*ARG[[:space:]]+DB_ROOT_PASSWORD([[:space:]]|$)' "$CF1" && pass "ARG DB_ROOT_PASSWORD" || fail "missing ARG DB_ROOT_PASSWORD"
  grep -qE '^[[:space:]]*ARG[[:space:]]+DB_ACME_DATABASE([[:space:]]|$)' "$CF1" && pass "ARG DB_ACME_DATABASE" || fail "missing ARG DB_ACME_DATABASE"
  grep -qE '^[[:space:]]*ENV[[:space:]]+MARIADB_ROOT_PASSWORD=.*DB_ROOT_PASSWORD' "$CF1" && pass "ENV MARIADB_ROOT_PASSWORD" || fail "missing ENV MARIADB_ROOT_PASSWORD"
  grep -qE '^[[:space:]]*ENV[[:space:]]+MARIADB_DATABASE=.*DB_ACME_DATABASE' "$CF1" && pass "ENV MARIADB_DATABASE" || fail "missing ENV MARIADB_DATABASE"
  grep -qE '^[[:space:]]*COPY[[:space:]]+.*sql/acmeData\.sql.*docker-entrypoint-initdb\.d' "$CF1" && pass "COPY -> /docker-entrypoint-initdb.d/" || fail "missing COPY sql/acmeData.sql"
fi

section "Image $IMG1"
if podman image exists "$IMG1" 2>/dev/null; then
  pass "$IMG1 exists locally"
  ENV_JSON=$(podman image inspect "$IMG1" --format '{{json .Config.Env}}' 2>/dev/null || echo '[]')
  echo "$ENV_JSON" | grep -q '"MARIADB_ROOT_PASSWORD=acme"' && pass "env MARIADB_ROOT_PASSWORD=acme" || fail "env wrong ($ENV_JSON)"
  echo "$ENV_JSON" | grep -q '"MARIADB_DATABASE=acme"' && pass "env MARIADB_DATABASE=acme" || fail "env wrong"
  if podman run --rm --entrypoint /bin/sh "$IMG1" -c 'test -f /docker-entrypoint-initdb.d/acmeData.sql' 2>/dev/null; then
    pass "/docker-entrypoint-initdb.d/acmeData.sql present"
  else
    fail "acmeData.sql missing in image"
  fi
else
  fail "$IMG1 not built"
fi

section "Containerfile.acme-db-exporter"
if [[ ! -f "$CF2" ]]; then fail "$CF2 missing"
else
  pass "$CF2 exists"
  grep -qiE '^[[:space:]]*FROM[[:space:]]+mariadb:latest' "$CF2" && pass "FROM mariadb:latest" || fail "missing FROM"
  grep -qE '^[[:space:]]*COPY[[:space:]]+.*scripts/exporter\.sh.*/scripts' "$CF2" && pass "COPY -> /scripts" || fail "missing COPY scripts/exporter.sh"
  grep -qE '^[[:space:]]*WORKDIR[[:space:]]+/scripts([[:space:]]|$)' "$CF2" && pass "WORKDIR /scripts" || fail "missing WORKDIR /scripts"
  grep -qE '^[[:space:]]*(CMD|ENTRYPOINT)[[:space:]].*exporter\.sh' "$CF2" && pass "CMD/ENTRYPOINT references exporter.sh" || fail "missing CMD"
fi

section "Image $IMG2"
if podman image exists "$IMG2" 2>/dev/null; then
  pass "$IMG2 exists locally"
  WD=$(podman image inspect "$IMG2" --format '{{.Config.WorkingDir}}' 2>/dev/null || echo '')
  [[ "$WD" == "/scripts" ]] && pass "WorkingDir=/scripts" || fail "WorkingDir=$WD (expected /scripts)"
  CMD_JSON=$(podman image inspect "$IMG2" --format '{{json .Config.Cmd}}' 2>/dev/null || echo '[]')
  EP_JSON=$(podman image inspect "$IMG2" --format '{{json .Config.Entrypoint}}' 2>/dev/null || echo 'null')
  echo "$CMD_JSON $EP_JSON" | grep -q 'exporter\.sh' && pass "CMD/Entrypoint references exporter.sh" || fail "CMD/Entrypoint wrong"
  if podman run --rm --entrypoint /bin/sh "$IMG2" -c 'test -f /scripts/exporter.sh' 2>/dev/null; then
    pass "/scripts/exporter.sh present"
  else
    fail "/scripts/exporter.sh missing"
  fi
else
  fail "$IMG2 not built"
fi

section "Registry ${REG}"
check_reg() {
  curl -fsS --max-time 5 "http://${REG}/v2/$1/tags/list" 2>/dev/null | grep -q '"latest"'
}
check_reg acmedb || check_reg acme-db \
  && pass "acme-db image in registry (${REG}/acmedb:latest)" \
  || fail "acme-db image missing in registry"
check_reg acmedbexporter || check_reg acme-db-exporter \
  && pass "acme-db-exporter image in registry (${REG}/acmedbexporter:latest)" \
  || fail "acme-db-exporter image missing in registry"

section "Persistence"
podman image exists "$IMG1" 2>/dev/null && podman image exists "$IMG2" 2>/dev/null \
  && pass "Both built images persist locally" || fail "Built images missing"
curl -fsS "http://${REG}/v2/_catalog" 2>/dev/null | grep -qE '(acmedb|acmedbexporter)' \
  && pass "Registry catalog contains acme entries" || fail "Registry catalog empty for acme"

TOTAL=$((PASS+FAIL))
printf '\n\033[1m================ RESULT ================\033[0m\n'
printf '  PASS: %d   FAIL: %d   WARN: %d\n  Score: %d/%d\n' "$PASS" "$FAIL" "$WARN" "$PASS" "$TOTAL"
printf '\033[1m========================================\033[0m\n'
(( FAIL > 0 )) && exit 1
exit 0
