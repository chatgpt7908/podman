#!/usr/bin/env bash
set -euo pipefail

REG_HOST_1="oci-registry"; REG_HOST_2="acmeregistry"; REG_PORT="5000"
WORKDIR="/home/desktop/workspace/acme-db"
SQLDIR="${WORKDIR}/sql"; SCRIPTDIR="${WORKDIR}/scripts"
BASE_IMG="docker.io/library/mariadb:latest"

log(){ printf '\n\033[1;34m[*]\033[0m %s\n' "$*"; }
ok(){  printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err(){ printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

command -v podman >/dev/null || { err "podman missing"; exit 1; }
[[ $EUID -eq 0 ]] || { err "Run as root: sudo bash q4.sh"; exit 1; }

for H in "$REG_HOST_1" "$REG_HOST_2" desktop; do
  grep -qE "127\.0\.0\.1[[:space:]]+${H}\b" /etc/hosts || echo "127.0.0.1 ${H}" >> /etc/hosts
done

mkdir -p /etc/containers/registries.conf.d
cat > /etc/containers/registries.conf.d/acme-registries.conf <<EOF
[[registry]]
location = "${REG_HOST_1}:${REG_PORT}"
insecure = true

[[registry]]
location = "${REG_HOST_2}:${REG_PORT}"
insecure = true
EOF

if podman container exists registry 2>/dev/null; then
  podman start registry >/dev/null 2>&1 || true
else
  podman run -d --name registry -p ${REG_PORT}:5000 docker.io/library/registry:2
fi

log "Waiting for registry"
ready=0
for i in $(seq 1 30); do
  curl -fsS "http://${REG_HOST_1}:${REG_PORT}/v2/" >/dev/null 2>&1 && { ready=1; break; }
  sleep 1
done
[[ $ready -eq 1 ]] || { err "Registry unreachable"; podman logs registry | tail -20; exit 1; }
ok "Registry is up"

if podman image exists "$BASE_IMG" 2>/dev/null; then
  ok "Base image $BASE_IMG already present"
else
  log "Pulling $BASE_IMG"
  podman pull "$BASE_IMG"
  ok "Base image pulled"
fi

log "Preparing ${WORKDIR}"
mkdir -p "$SQLDIR" "$SCRIPTDIR"
chmod 755 "$WORKDIR" "$SQLDIR" "$SCRIPTDIR"

cat > "$SQLDIR/acmeData.sql" <<'SQL'
CREATE DATABASE IF NOT EXISTS acme;
USE acme;
CREATE TABLE IF NOT EXISTS customers (
    id    INT AUTO_INCREMENT PRIMARY KEY,
    name  VARCHAR(100) NOT NULL,
    email VARCHAR(100) NOT NULL
);
INSERT INTO customers (name, email) VALUES
    ('Alice',   'alice@acme.example'),
    ('Bob',     'bob@acme.example'),
    ('Charlie', 'charlie@acme.example');
SQL
chmod 644 "$SQLDIR/acmeData.sql"

cat > "$SCRIPTDIR/exporter.sh" <<'SH'
#!/bin/bash
set -e
BACKUP_DIR="${BACKUP_DIR:-/export}"
mkdir -p "$BACKUP_DIR"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
mysqldump --all-databases --single-transaction \
    -uroot -p"${MARIADB_ROOT_PASSWORD}" \
    > "${BACKUP_DIR}/backup_${TIMESTAMP}.sql"
echo "Backup written to ${BACKUP_DIR}/backup_${TIMESTAMP}.sql"
SH
chmod 755 "$SCRIPTDIR/exporter.sh"

cat > "$WORKDIR/Containerfile.acme-db" <<'CF1'
# TODO: add build instructions for acme-db
# Base: mariadb:latest
# ARG: DB_ROOT_PASSWORD, DB_ACME_DATABASE
# ENV: MARIADB_ROOT_PASSWORD, MARIADB_DATABASE
# COPY: ./sql/acmeData.sql -> /docker-entrypoint-initdb.d/
CF1
cat > "$WORKDIR/Containerfile.acme-db-exporter" <<'CF2'
# TODO: add build instructions for acme-db-exporter
# Base: mariadb:latest
# COPY: ./scripts/exporter.sh -> /scripts/
# WORKDIR: /scripts
# CMD: /scripts/exporter.sh
CF2
chmod 644 "$WORKDIR/Containerfile.acme-db" "$WORKDIR/Containerfile.acme-db-exporter"
ok "Created sql/acmeData.sql, scripts/exporter.sh, and Containerfile stubs"

# Clean state
podman rmi -f acme-db:latest acme-db-exporter:latest \
            "${REG_HOST_2}:${REG_PORT}/acmedb:latest" \
            "${REG_HOST_2}:${REG_PORT}/acmedbexporter:latest" >/dev/null 2>&1 || true
podman rm -f test-acme-db test-acme-db-exporter >/dev/null 2>&1 || true

ok "Ready. Update Containerfiles, build and push per the task."
