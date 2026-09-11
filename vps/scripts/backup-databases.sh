#!/usr/bin/env bash
#
# Backup de las bases SQLite de todas las apps del VPS.
# Documentacion completa: ../backups.md
#
# Instalacion en el VPS:  /srv/scripts/backup-databases.sh
# Uso:                    /srv/scripts/backup-databases.sh
#
# NO usa "cp" sobre las bases: con WAL activo eso puede producir un archivo
# inconsistente. Usa la API de backup online de SQLite (".backup"), que es
# segura con la aplicacion corriendo.

set -Eeuo pipefail

# --- Configuracion (overrideable por variable de entorno, para poder probar) ---
STORAGE_ROOT="${STORAGE_ROOT:-/srv/storage}"
BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
DOCKER_VOLUME_ROOT="${DOCKER_VOLUME_ROOT:-/var/lib/docker/volumes}"

# Volumenes Docker nombrados que contienen una SQLite (apps que todavia no
# usan bind mount). Formato: "<etiqueta>:<nombre_volumen>:<archivo.db>"
NAMED_VOLUME_DBS="${NAMED_VOLUME_DBS:-vetadmin:vet-admin_sqlite_data:vetadmin.db}"

KEEP_DAILY="${KEEP_DAILY:-7}"
KEEP_WEEKLY="${KEEP_WEEKLY:-4}"
WEEKLY_ON="${WEEKLY_ON:-7}"          # dia de la semana para promover a semanal (7 = domingo)

# Destino externo de rclone. Vacio = no subir nada (solo backup local).
RCLONE_REMOTE="${RCLONE_REMOTE:-}"   # ej: "backup-cifrado:vps-frodosoft"

DATE="$(date +%F)"
WEEK="$(date +%G-W%V)"
DOW="$(date +%u)"
DAILY_DIR="$BACKUP_ROOT/daily/$DATE"
LOG_FILE="$BACKUP_ROOT/backup.log"

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG_FILE" >&2; }

FAILURES=0
fail() { log "ERROR: $*"; FAILURES=$((FAILURES + 1)); }

mkdir -p "$BACKUP_ROOT" "$DAILY_DIR"
log "=== Inicio backup $DATE ==="

command -v sqlite3 >/dev/null 2>&1 || { log "FATAL: falta sqlite3 (apt-get install -y sqlite3)"; exit 1; }

# --- Respalda una base: snapshot consistente -> integrity check -> comprimir ---
backup_db() {
    local label="$1" src="$2"
    local tmp="$DAILY_DIR/.${label}.tmp.db"
    local dest="$DAILY_DIR/${label}.db.gz"

    if [[ ! -f "$src" ]]; then
        fail "$label: no existe $src"
        return
    fi

    # .backup usa la API online de SQLite: seguro con la app escribiendo.
    if ! sqlite3 "$src" ".backup '$tmp'" 2>>"$LOG_FILE"; then
        fail "$label: fallo el snapshot de $src"
        rm -f "$tmp"
        return
    fi

    # Verificar el snapshot, no el original: lo que importa es que la copia sirva.
    local check
    check="$(sqlite3 "$tmp" "PRAGMA integrity_check;" 2>>"$LOG_FILE" || echo "error")"
    if [[ "$check" != "ok" ]]; then
        fail "$label: integrity_check fallo -> $check"
        rm -f "$tmp"
        return
    fi

    gzip -c "$tmp" > "$dest"
    rm -f "$tmp"
    log "$label: OK ($(du -h "$dest" | cut -f1))"
}

# --- Descubrimiento automatico de bases en bind mounts ---
# Se descubren en vez de listarse a mano para que una empresa/cliente nuevo
# entre al backup solo, sin que nadie se acuerde de editar este script.
found_any=0
while IFS= read -r db; do
    found_any=1
    # /srv/storage/<app>/<slug>/database/<archivo>.db  ->  <app>__<slug>__<archivo>
    # La etiqueta sale de la ruta relativa, sacando el componente "database"
    # (que no aporta) y uniendo el resto con "__":
    #   kinetic/VanesaRodriguez/database/kinetic.db -> kinetic__VanesaRodriguez__kinetic
    #   monitoreos-rivara/database/monitoreos.db    -> monitoreos-rivara__monitoreos
    #   monitoreos-rivara/backup-viejo.db           -> monitoreos-rivara__backup-viejo
    # Asi funciona con cualquier profundidad, no solo con la de tres niveles
    # que usan kinetic y frodosoft.
    rel="${db#"$STORAGE_ROOT"/}"
    rel="${rel%.db}"
    etiqueta="$(printf '%s' "$rel" | sed 's|/database/|/|g; s|/|__|g')"
    backup_db "$etiqueta" "$db"
    # Se buscan TODAS las bases bajo /srv/storage, no solo las que estan dentro
    # de una carpeta "database/". Antes se exigia -path '*/database/*', y una
    # base suelta en otro lado no la respaldaba NADIE: este script la ignoraba
    # por la ruta, y backup-storage.sh excluye los *.db a proposito para no
    # copiar bases en crudo. Caso real: monitoreos-rivara guardaba un
    # backup-antes-de-emails.db en la raiz de su carpeta, invisible para los dos.
done < <(find "$STORAGE_ROOT" -type f -name '*.db' 2>/dev/null | sort)

[[ "$found_any" -eq 1 ]] || log "AVISO: no se encontro ninguna base bajo $STORAGE_ROOT"

# --- Bases que siguen en volumenes Docker nombrados ---
for entry in $NAMED_VOLUME_DBS; do
    [[ -n "$entry" ]] || continue
    IFS=: read -r label volume dbfile <<< "$entry"
    mountpoint="$DOCKER_VOLUME_ROOT/$volume/_data"
    if command -v docker >/dev/null 2>&1; then
        real="$(docker volume inspect -f '{{.Mountpoint}}' "$volume" 2>/dev/null || true)"
        [[ -n "$real" ]] && mountpoint="$real"
    fi
    backup_db "${label}__${dbfile%.db}" "$mountpoint/$dbfile"
done

# --- Manifiesto: que se respaldo y con que hash, para poder verificar despues ---
( cd "$DAILY_DIR" && sha256sum ./*.db.gz > MANIFEST.sha256 2>/dev/null ) || true

# --- Promocion a semanal ---
if [[ "$DOW" == "$WEEKLY_ON" ]]; then
    mkdir -p "$BACKUP_ROOT/weekly"
    rm -rf "$BACKUP_ROOT/weekly/$WEEK"
    cp -a "$DAILY_DIR" "$BACKUP_ROOT/weekly/$WEEK"
    log "Promovido a semanal: $WEEK"
fi

# --- Rotacion ---
# Solo se rota si no hubo fallas: si el backup de hoy salio mal, no se borran
# los buenos de dias anteriores.
rotate() {
    local dir="$1" keep="$2" kind="$3" old
    [[ -d "$dir" ]] || return 0
    while IFS= read -r old; do
        [[ -n "$old" ]] || continue
        rm -rf "$old"
        log "Rotado ($kind): $(basename "$old")"
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d | sort | head -n -"$keep")
}

if [[ "$FAILURES" -eq 0 ]]; then
    rotate "$BACKUP_ROOT/daily"  "$KEEP_DAILY"  "diario"
    rotate "$BACKUP_ROOT/weekly" "$KEEP_WEEKLY" "semanal"
else
    log "AVISO: hubo $FAILURES falla(s) -- se omite la rotacion para no borrar backups buenos"
fi

# --- Copia fuera del VPS ---
if [[ -n "$RCLONE_REMOTE" ]]; then
    if command -v rclone >/dev/null 2>&1; then
        # Se sube cada subcarpeta por separado y solo si existe: "weekly" recien
        # aparece el primer domingo, y sincronizar un origen inexistente hace
        # fallar a rclone, marcando como fallida una corrida que estuvo bien.
        upload_ok=1
        for sub in daily weekly; do
            [[ -d "$BACKUP_ROOT/$sub" ]] || continue
            rclone sync "$BACKUP_ROOT/$sub" "$RCLONE_REMOTE/$sub" \
                --config "${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}" \
                2>>"$LOG_FILE" || upload_ok=0
        done
        if [[ "$upload_ok" -eq 1 ]]; then
            log "Subido a $RCLONE_REMOTE"
        else
            fail "rclone: fallo la subida a $RCLONE_REMOTE"
        fi
    else
        fail "RCLONE_REMOTE configurado pero rclone no esta instalado"
    fi
else
    log "AVISO: sin RCLONE_REMOTE -- backup SOLO local (no protege contra perder el VPS)"
fi

log "=== Fin backup $DATE -- $FAILURES falla(s) ==="
exit "$( [[ "$FAILURES" -eq 0 ]] && echo 0 || echo 1 )"
