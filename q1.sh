#!/usr/bin/env bash
set -euo pipefail

REG_HOST="oci-registry"; REG_PORT="5000"
IMG="${REG_HOST}:${REG_PORT}/nginx:latest"
WORKDIR="/home/desktop/workspace/acme-demo-html"
CONTAINER="acme-demo-html"

log(){ printf '\n\033[1;34m[*]\033[0m %s\n' "$*"; }
ok(){  printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err(){ printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

command -v podman >/dev/null || { err "podman missing: apt-get install -y podman"; exit 1; }
[[ $EUID -eq 0 ]]          || { err "Run as root: sudo bash q1.sh"; exit 1; }

grep -qE "127\.0\.0\.1[[:space:]]+${REG_HOST}\b" /etc/hosts \
  || echo "127.0.0.1 ${REG_HOST}" >> /etc/hosts
grep -qE "127\.0\.0\.1[[:space:]]+desktop\b"     /etc/hosts \
  || echo "127.0.0.1 desktop"     >> /etc/hosts

mkdir -p /etc/containers/registries.conf.d
cat > /etc/containers/registries.conf.d/oci-registry.conf <<EOF
[[registry]]
location = "${REG_HOST}:${REG_PORT}"
insecure = true
EOF

if podman container exists registry 2>/dev/null; then
  podman start registry >/dev/null 2>&1 || true
else
  podman run -d --name registry -p ${REG_PORT}:5000 docker.io/library/registry:2
fi

log "Waiting for registry ${REG_HOST}:${REG_PORT}"
ready=0
for i in $(seq 1 30); do
  if curl -fsS "http://${REG_HOST}:${REG_PORT}/v2/" >/dev/null 2>&1; then
    ready=1; break
  fi
  sleep 1
done
if [[ $ready -ne 1 ]]; then
  err "Registry unreachable after 30s. Last logs:"
  podman logs registry | tail -20 || true
  exit 1
fi
ok "Registry is up"

log "Seeding ${IMG}"
podman pull docker.io/library/nginx:latest
podman tag  docker.io/library/nginx:latest "${IMG}"
podman push --tls-verify=false "${IMG}"
ok "Image pushed to registry"

log "Preparing ${WORKDIR}"
mkdir -p "${WORKDIR}"
chmod 755 "${WORKDIR}"
echo "Welcome in Podman" > "${WORKDIR}/index.html"
chmod 644 "${WORKDIR}/index.html"

podman rm -f "${CONTAINER}" >/dev/null 2>&1 || true

if ss -tln 2>/dev/null | grep -q ':8001 '; then
  err "Port 8001 is already in use — stop that process before step 3"
else
  ok "Port 8001 is free"
fi

ok "Ready. Run the 6 solution steps manually."
