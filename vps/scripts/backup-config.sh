#!/usr/bin/env bash
#
# Backup de la CONFIGURACION del VPS: todo lo que no vive en ningun repo y que,
# si se pierde el servidor, habria que reconstruir a mano.
#
# Instalacion en el VPS:  /srv/scripts/backup-config.sh
# Documentacion:          ../backups.md seccion 6
#
# Esto NO es una imagen del VPS. Para restaurar la maquina entera se usa el
# snapshot de Hostinger (nivel hipervisor) -- ver ../backups.md. Este script
# cubre lo chico y critico: secretos, configuracion de Nginx, cron, firewall.
#
# 🔴 EL TAR RESULTANTE CONTIENE SECRETOS EN CLARO (JWT_SECRET de cada cliente,
# la password SMTP de Mailgun, hashes de Basic Auth). Solo puede subirse a un
# destino CIFRADO (el remote "crypt" de rclone, ver ../backups.md seccion 5).

set -Eeuo pipefail

BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
DOCKER_ROOT="${DOCKER_ROOT:-/srv/docker}"
NGINX_ROOT="${NGINX_ROOT:-/etc/nginx}"
LOG_FILE="$BACKUP_ROOT/backup-config.log"

CONFIG_DEST="${CONFIG_DEST:-}"          # remote rclone CIFRADO, ej. "backup-cifrado:config"
RCLONE_CONFIG_PATH="${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}"
KEEP_CONFIG="${KEEP_CONFIG:-14}"

DATE="$(date +%F)"
OUT_DIR="$BACKUP_ROOT/config"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG_FILE" >&2; }

mkdir -p "$BACKUP_ROOT" "$OUT_DIR" "$STAGE/config"
log "=== Inicio backup de configuracion $DATE ==="

# --- Nginx: sitios y config principal ---
if [[ -d "$NGINX_ROOT" ]]; then
    mkdir -p "$STAGE/config/nginx"
    cp -a "$NGINX_ROOT/sites-available" "$STAGE/config/nginx/" 2>/dev/null || true
    cp -a "$NGINX_ROOT/nginx.conf"      "$STAGE/config/nginx/" 2>/dev/null || true
    # Que sitios estan habilitados (sites-enabled son symlinks, guardamos la lista)
    ls -la "$NGINX_ROOT/sites-enabled" > "$STAGE/config/nginx/sites-enabled.txt" 2>/dev/null || true
    # Basic Auth de las herramientas admin
    cp -a "$NGINX_ROOT"/.htpasswd_* "$STAGE/config/nginx/" 2>/dev/null || true
    log "Nginx: $(find "$STAGE/config/nginx" -type f | wc -l) archivos"
fi

# --- .env de cada app/cliente + secretos de Docker ---
# Son el hueco mas grave: contienen JWT_SECRET (perderlo invalida todas las
# sesiones) y la password SMTP de Mailgun. No estan en ningun repo por diseño.
if [[ -d "$DOCKER_ROOT" ]]; then
    mkdir -p "$STAGE/config/docker"
    while IFS= read -r f; do
        rel="${f#"$DOCKER_ROOT"/}"
        mkdir -p "$STAGE/config/docker/$(dirname "$rel")"
        cp -a "$f" "$STAGE/config/docker/$rel"
    done < <(find "$DOCKER_ROOT" \
                  \( -name '.env' -o -name '*.env' -o -path '*/secrets/*' \) \
                  -type f 2>/dev/null)
    log "Docker (.env + secrets): $(find "$STAGE/config/docker" -type f | wc -l) archivos"

    # docker-compose.yml de cada cliente: estan en los repos, pero tenerlos aca
    # deja el estado exacto que estaba corriendo, sin depender de que el repo
    # no haya cambiado desde el ultimo deploy.
    while IFS= read -r f; do
        rel="${f#"$DOCKER_ROOT"/}"
        mkdir -p "$STAGE/config/docker/$(dirname "$rel")"
        cp -a "$f" "$STAGE/config/docker/$rel"
    done < <(find "$DOCKER_ROOT" -name 'docker-compose.y*ml' -type f 2>/dev/null)
fi

# --- Estado del sistema (para poder reconstruir, no para restaurar tal cual) ---
mkdir -p "$STAGE/config/sistema"
{
    echo "# Generado por backup-config.sh el $(date '+%F %T')"
    echo "# Hostname: $(hostname)"
    echo "# Kernel:   $(uname -a)"
} > "$STAGE/config/sistema/INFO.txt"

crontab -l                      > "$STAGE/config/sistema/crontab-root.txt"    2>/dev/null || true
cp -a /etc/cron.d                 "$STAGE/config/sistema/" 2>/dev/null || true
ufw status verbose              > "$STAGE/config/sistema/ufw.txt"             2>/dev/null || true
docker ps -a --format '{{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' \
                                > "$STAGE/config/sistema/docker-ps.txt"       2>/dev/null || true
docker volume ls                > "$STAGE/config/sistema/docker-volumes.txt"  2>/dev/null || true
docker network ls               > "$STAGE/config/sistema/docker-networks.txt" 2>/dev/null || true
dpkg --get-selections           > "$STAGE/config/sistema/paquetes.txt"        2>/dev/null || true
cp -a /etc/fstab /etc/hosts /etc/timezone "$STAGE/config/sistema/" 2>/dev/null || true
cp -a /etc/ssh/sshd_config      "$STAGE/config/sistema/" 2>/dev/null || true
# Claves publicas autorizadas (las privadas NO se respaldan a proposito)
cp -a /root/.ssh/authorized_keys "$STAGE/config/sistema/" 2>/dev/null || true

log "Sistema: $(find "$STAGE/config/sistema" -type f | wc -l) archivos"

# --- Empaquetar ---
TARBALL="$OUT_DIR/config-$DATE.tar.gz"
tar -czf "$TARBALL" -C "$STAGE" config
chmod 600 "$TARBALL"    # contiene secretos en claro
log "Paquete: $TARBALL ($(du -h "$TARBALL" | cut -f1))"

# --- Rotacion local ---
while IFS= read -r old; do
    [[ -n "$old" ]] || continue
    rm -f "$old"; log "Rotado: $(basename "$old")"
done < <(find "$OUT_DIR" -maxdepth 1 -name 'config-*.tar.gz' -type f | sort | head -n -"$KEEP_CONFIG")

# --- Copia externa ---
if [[ -n "$CONFIG_DEST" ]]; then
    if rclone sync "$OUT_DIR" "$CONFIG_DEST" --config "$RCLONE_CONFIG_PATH" 2>>"$LOG_FILE"; then
        log "Subido a $CONFIG_DEST"
    else
        log "ERROR: fallo la subida a $CONFIG_DEST"
        exit 1
    fi
else
    log "AVISO: sin CONFIG_DEST -- copia SOLO local. Recorda que este paquete tiene"
    log "       secretos en claro: subilo unicamente a un remote CIFRADO (crypt)."
fi

log "=== Fin backup de configuracion $DATE ==="
