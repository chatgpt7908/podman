#!/usr/bin/env bash
set -euo pipefail

REG_HOST="oci-registry"; REG_PORT="5000"
IMG_BACKEND="${REG_HOST}:${REG_PORT}/acme:wp-backend"
IMG_APP="${REG_HOST}:${REG_PORT}/acme:wp-app"
IMG_FRONTEND="${REG_HOST}:${REG_PORT}/acme:wp-frontend"
BUILD_ROOT="/tmp/acme-wp-build"

log(){ printf '\n\033[1;34m[*]\033[0m %s\n' "$*"; }
ok(){  printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
err(){ printf '\033[1;31m[!]\033[0m %s\n' "$*" >&2; }

command -v podman >/dev/null || { err "podman missing"; exit 1; }
[[ $EUID -eq 0 ]] || { err "Run as root: sudo bash q5.sh"; exit 1; }

for H in "$REG_HOST" desktop; do
  grep -qE "127\.0\.0\.1[[:space:]]+${H}\b" /etc/hosts || echo "127.0.0.1 ${H}" >> /etc/hosts
done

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

log "Waiting for registry"
ready=0
for i in $(seq 1 30); do
  curl -fsS "http://${REG_HOST}:${REG_PORT}/v2/" >/dev/null 2>&1 && { ready=1; break; }
  sleep 1
done
[[ $ready -eq 1 ]] || { err "Registry unreachable"; exit 1; }
ok "Registry is up"

build() {
  local TAG="$1" DIR="$2"
  if podman image exists "$TAG" 2>/dev/null; then
    ok "Image $TAG already present"
    return
  fi
  log "Building $TAG"
  podman build -t "$TAG" "$DIR"
  podman push --tls-verify=false "$TAG"
  ok "Built and pushed $TAG"
}

# ---- wp-backend (mariadb) ----
if ! podman image exists "$IMG_BACKEND" 2>/dev/null; then
  rm -rf "$BUILD_ROOT/backend"; mkdir -p "$BUILD_ROOT/backend"
  cat > "$BUILD_ROOT/backend/Containerfile" <<'CF'
FROM docker.io/library/mariadb:latest
ENV MARIADB_ROOT_PASSWORD=acme
ENV MARIADB_DATABASE=wordpress
ENV MARIADB_USER=wp
ENV MARIADB_PASSWORD=wp
CF
  build "$IMG_BACKEND" "$BUILD_ROOT/backend"
else
  ok "$IMG_BACKEND present"
fi

# ---- wp-app (wordpress php-fpm + wp-cli + setup entrypoint) ----
if ! podman image exists "$IMG_APP" 2>/dev/null; then
  rm -rf "$BUILD_ROOT/app"; mkdir -p "$BUILD_ROOT/app"
  cat > "$BUILD_ROOT/app/Containerfile" <<'CF'
FROM docker.io/library/wordpress:php8.2-fpm
ENV WORDPRESS_DB_HOST=acme-wp-backend
ENV WORDPRESS_DB_USER=wp
ENV WORDPRESS_DB_PASSWORD=wp
ENV WORDPRESS_DB_NAME=wordpress
RUN apt-get update \
 && apt-get install -y --no-install-recommends default-mysql-client curl ca-certificates \
 && curl -fsSL https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar -o /usr/local/bin/wp \
 && chmod +x /usr/local/bin/wp \
 && rm -rf /var/lib/apt/lists/*
COPY setup.sh /usr/local/bin/wp-setup.sh
RUN chmod +x /usr/local/bin/wp-setup.sh
ENTRYPOINT ["/usr/local/bin/wp-setup.sh"]
CMD ["php-fpm"]
CF
  cat > "$BUILD_ROOT/app/setup.sh" <<'SH'
#!/bin/bash
set -e
HOST="${WORDPRESS_DB_HOST:-acme-wp-backend}"
USER="${WORDPRESS_DB_USER:-wp}"
PASS="${WORDPRESS_DB_PASSWORD:-wp}"
NAME="${WORDPRESS_DB_NAME:-wordpress}"
echo "Waiting for DB $HOST..."
until mysqladmin ping -h "$HOST" -u"$USER" -p"$PASS" --silent 2>/dev/null; do sleep 2; done

if [ ! -f /var/www/html/wp-load.php ]; then
  cp -a /usr/src/wordpress/. /var/www/html/
fi

if [ ! -f /var/www/html/wp-config.php ]; then
  wp config create --path=/var/www/html --allow-root --force \
    --dbname="$NAME" --dbuser="$USER" --dbpass="$PASS" --dbhost="$HOST"
fi

if ! wp core is-installed --path=/var/www/html --allow-root 2>/dev/null; then
  wp core install --path=/var/www/html --allow-root \
    --url="http://localhost:8003" \
    --title="Welcome to ACME Corporation" \
    --admin_user=admin --admin_password=admin --admin_email=admin@acme.example
fi

exec docker-entrypoint.sh php-fpm
SH
  chmod +x "$BUILD_ROOT/app/setup.sh"
  build "$IMG_APP" "$BUILD_ROOT/app"
else
  ok "$IMG_APP present"
fi

# ---- wp-frontend (nginx + fastcgi to acme-wp-app) ----
if ! podman image exists "$IMG_FRONTEND" 2>/dev/null; then
  rm -rf "$BUILD_ROOT/frontend"; mkdir -p "$BUILD_ROOT/frontend"
  cat > "$BUILD_ROOT/frontend/Containerfile" <<'CF'
FROM docker.io/library/nginx:latest
COPY default.conf /etc/nginx/conf.d/default.conf
CF
  cat > "$BUILD_ROOT/frontend/default.conf" <<'NGINX'
upstream php {
    server acme-wp-app:9000;
}
server {
    listen 80;
    server_name _;
    root /var/www/html;
    index index.php index.html;

    location / {
        try_files $uri $uri/ /index.php?$args;
    }
    location ~ \.php$ {
        fastcgi_pass php;
        fastcgi_index index.php;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
    }
    location ~ /\.ht { deny all; }
}
NGINX
  build "$IMG_FRONTEND" "$BUILD_ROOT/frontend"
else
  ok "$IMG_FRONTEND present"
fi

# Clean slate so the task can be solved manually from scratch
podman rm -f acme-wp-backend acme-wp-app acme-wp-frontend >/dev/null 2>&1 || true
podman volume rm -f acme-wp-backend acme-wp-app >/dev/null 2>&1 || true
podman network rm -f acme-wp >/dev/null 2>&1 || true

if ss -tln 2>/dev/null | grep -q ':8003 '; then
  err "Port 8003 already in use"
else
  ok "Port 8003 is free"
fi

ok "Ready. Run the Q5 solution steps manually."
