#!/usr/bin/env bash
set -euo pipefail

REG_HOST="oci-registry"; REG_PORT="5000"
ACME_IMG="${REG_HOST}:${REG_PORT}/nginx:acme"
BUILD_DIR="/tmp/nginx-acme-build"
C1="acme-demo-runtime_1"
C2="acme-demo-runtime_2"

log(){ printf '\n\033[1;34m[*]\033[0m %s\n' "$*"; }
ok(){  printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err(){ printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

command -v podman >/dev/null || { err "podman missing"; exit 1; }
[[ $EUID -eq 0 ]] || { err "Run as root: sudo bash q3.sh"; exit 1; }

# /etc/hosts
grep -qE "127\.0\.0\.1[[:space:]]+${REG_HOST}\b" /etc/hosts \
  || echo "127.0.0.1 ${REG_HOST}" >> /etc/hosts
grep -qE "127\.0\.0\.1[[:space:]]+desktop\b" /etc/hosts \
  || echo "127.0.0.1 desktop" >> /etc/hosts

# Insecure registry
mkdir -p /etc/containers/registries.conf.d
cat > /etc/containers/registries.conf.d/oci-registry.conf <<EOF
[[registry]]
location = "${REG_HOST}:${REG_PORT}"
insecure = true
EOF

# Registry up
if podman container exists registry 2>/dev/null; then
  podman start registry >/dev/null 2>&1 || true
else
  podman run -d --name registry -p ${REG_PORT}:5000 docker.io/library/registry:2
fi

log "Waiting for registry"
ready=0
for i in $(seq 1 30); do
  curl -fsS "http://${REG_HOST}:${REG_PORT}/v2/" >/dev/null 2>&1 && { ready=1; break; }
  sleep 1
done
[[ $ready -eq 1 ]] || { err "Registry unreachable"; podman logs registry | tail -20; exit 1; }
ok "Registry is up"

# Build nginx:acme if not present
if podman image exists "$ACME_IMG" 2>/dev/null; then
  ok "Image ${ACME_IMG} already present locally"
else
  log "Building ${ACME_IMG}"
  rm -rf "$BUILD_DIR"; mkdir -p "$BUILD_DIR/entrypoint.d"

  cat > "$BUILD_DIR/Dockerfile" <<'DOCKERFILE'
FROM docker.io/library/nginx:latest
COPY entrypoint.d/40-welcome.sh /docker-entrypoint.d/40-welcome.sh
RUN chmod +x /docker-entrypoint.d/40-welcome.sh
DOCKERFILE

  cat > "$BUILD_DIR/entrypoint.d/40-welcome.sh" <<'ENTRY'
#!/bin/sh
set -eu
if [ -n "${WELCOME_MESSAGE:-}" ]; then
    msg="${WELCOME_MESSAGE}"
elif [ -n "${WELCOME_MASSAGE:-}" ]; then
    msg="${WELCOME_MASSAGE}"
else
    exit 0
fi
printf '%s\n' "${msg}" > /usr/share/nginx/html/index.html
ENTRY
  chmod +x "$BUILD_DIR/entrypoint.d/40-welcome.sh"

  podman build -t "$ACME_IMG" "$BUILD_DIR"
  ok "Built ${ACME_IMG}"
fi

# Push to registry (idempotent)
log "Pushing ${ACME_IMG} to registry"
podman push --tls-verify=false "$ACME_IMG"
ok "Image pushed"

# Clean slate
podman rm -f "$C1" "$C2" >/dev/null 2>&1 || true

# Port sanity
if ss -tln 2>/dev/null | grep -q ':8080 '; then
  err "Port 8080 already in use — stop that process before running containers"
else
  ok "Port 8080 is free"
fi

ok "Ready. Run the Q3 solution steps manually."
