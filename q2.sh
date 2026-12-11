#!/usr/bin/env bash
set -euo pipefail

REG_HOST="oci-registry"; REG_PORT="5000"
IMG="${REG_HOST}:${REG_PORT}/nginx:latest"
WORKROOT="/home/desktop/workspace/acme-demo-nginx"
HTMLDIR="${WORKROOT}/html"
CONFDIR="${WORKROOT}/conf/nginx"
CONTAINER="acme-demo-nginx"

log(){ printf '\n\033[1;34m[*]\033[0m %s\n' "$*"; }
ok(){  printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err(){ printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

command -v podman >/dev/null || { err "podman missing"; exit 1; }
[[ $EUID -eq 0 ]] || { err "Run as root: sudo bash q2.sh"; exit 1; }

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

# Start registry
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

# Seed image (skip if already present)
if curl -fsS "http://${REG_HOST}:${REG_PORT}/v2/nginx/tags/list" 2>/dev/null | grep -q '"latest"'; then
  ok "Image already in registry"
else
  log "Seeding ${IMG}"
  podman pull docker.io/library/nginx:latest
  podman tag  docker.io/library/nginx:latest "${IMG}"
  podman push --tls-verify=false "${IMG}"
  ok "Image pushed"
fi

# Workspace files
log "Preparing ${WORKROOT}"
mkdir -p "${HTMLDIR}" "${CONFDIR}"
chmod 755 "${WORKROOT}" "${HTMLDIR}" "${CONFDIR}"

echo "Welcome to ACME Corporation" > "${HTMLDIR}/index.html"
chmod 644 "${HTMLDIR}/index.html"

cat > "${CONFDIR}/default.conf" <<'NGINX'
server {
    listen       80;
    listen  [::]:80;
    server_name  localhost;

    location / {
        root   /html;
        index  index.html index.htm;
    }

    error_page   500 502 503 504  /50x.html;
    location = /50x.html {
        root   /usr/share/nginx/html;
    }
}
NGINX
chmod 644 "${CONFDIR}/default.conf"
ok "Created html/index.html and conf/nginx/default.conf"

# Clean slate
podman rm -f "${CONTAINER}" >/dev/null 2>&1 || true

# Port sanity
if ss -tln 2>/dev/null | grep -q ':8002 '; then
  err "Port 8002 already in use"
else
  ok "Port 8002 is free"
fi

ok "Ready. Run the Q2 solution steps manually."
