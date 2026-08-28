#!/usr/bin/env bash
#
# Backup de los ARCHIVOS de /srv/storage (documentos, estudios, formularios,
# certificados ARCA, planillas). Las BASES las respalda backup-databases.sh,
# que es un problema distinto -- ver ../backups.md.
#
# Instalacion en el VPS:  /srv/scripts/backup-storage.sh
#
# Por que un script aparte y no un tar diario junto con las bases: estos
# archivos son muchos, grandes y casi nunca cambian (solo se agregan). Volver
# a empaquetar todo cada noche gastaria disco y ancho de banda para subir
# una y otra vez lo mismo. rclone sincroniza solo lo que cambio.

set -Eeuo pipefail

STORAGE_ROOT="${STORAGE_ROOT:-/srv/storage}"
BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
LOG_FILE="$BACKUP_ROOT/backup-storage.log"

# Copia local. Vacio para desactivarla (por ejemplo si el disco queda corto).
LOCAL_DEST="${LOCAL_DEST:-$BACKUP_ROOT/storage}"

# Copia externa: un remote de rclone (ej. "backup-cifrado:storage").
# Vacio = solo copia local.
STORAGE_DEST="${STORAGE_DEST:-}"
RCLONE_CONFIG_PATH="${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}"

# Dias que se conservan los archivos borrados/pisados antes de descartarlos.
KEEP_ARCHIVE_DAYS="${KEEP_ARCHIVE_DAYS:-30}"

DATE="$(date +%F)"

log() { printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG_FILE" >&2; }

FAILURES=0
fail() { log "ERROR: $*"; FAILURES=$((FAILURES + 1)); }

mkdir -p "$BACKUP_ROOT"
log "=== Inicio backup de storage $DATE ==="

command -v rclone >/dev/null 2>&1 || { log "FATAL: falta rclone (apt-get install -y rclone)"; exit 1; }
[[ -d "$STORAGE_ROOT" ]] || { log "FATAL: no existe $STORAGE_ROOT"; exit 1; }

if [[ -z "$LOCAL_DEST" && -z "$STORAGE_DEST" ]]; then
    log "FATAL: no hay ningun destino configurado (LOCAL_DEST y STORAGE_DEST vacios)"
    exit 1
fi

# --- Sincroniza el storage a un destino, con proteccion contra borrados ---
#
# Por que --backup-dir: "rclone sync" hace un espejo. Si un archivo se borra en
# el VPS (por error, por un bug, o por alguien malintencionado), el sync
# propaga ese borrado al destino y la unica copia desaparece. Con --backup-dir,
# lo que se iba a borrar o pisar se mueve antes a archivo/<fecha>/ en vez de
# perderse. Es la diferencia entre un espejo y un backup.
#
# Las bases quedan afuera a proposito: ya las respalda backup-databases.sh con
# un snapshot consistente. Copiar el .db en crudo mientras la app escribe es
# justamente lo que ese otro script evita; no tiene sentido rehacerlo mal aca.
sync_to() {
    local dest="$1" etiqueta="$2"
    local actual="${dest%/}/actual"
    local archivo="${dest%/}/archivo/$DATE"

    log "[$etiqueta] $STORAGE_ROOT -> $actual (archivo: $archivo)"

    if rclone sync "$STORAGE_ROOT" "$actual" \
            --config "$RCLONE_CONFIG_PATH" \
            --backup-dir "$archivo" \
            --exclude "**/database/**" \
            --exclude "*.db" \
            --exclude "*.db-wal" \
            --exclude "*.db-shm" \
            --exclude "**/.tmp/**" \
            --links \
            --stats-one-line \
            --stats 0 \
            2>>"$LOG_FILE"; then
        log "[$etiqueta] OK"
    else
        fail "[$etiqueta] fallo la sincronizacion a $actual"
        return 1
    fi
}

# --- Purga de archivos viejos en un destino ---
purge_archive() {
    local dest="$1" etiqueta="$2" cutoff dir
    cutoff="$(date -d "$KEEP_ARCHIVE_DAYS days ago" +%F 2>/dev/null || true)"
    [[ -n "$cutoff" ]] || return 0

    while IFS= read -r dir; do
        dir="${dir%/}"
        # Guard: solo se tocan directorios con formato de fecha, nunca otra cosa.
        [[ "$dir" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || continue
        if [[ "$dir" < "$cutoff" ]]; then
            rclone purge "${dest%/}/archivo/$dir" --config "$RCLONE_CONFIG_PATH" 2>>"$LOG_FILE" \
                && log "[$etiqueta] Archivo purgado: $dir"
        fi
    done < <(rclone lsf "${dest%/}/archivo" --dirs-only --config "$RCLONE_CONFIG_PATH" 2>/dev/null || true)
}

# --- Copia local ---
# Va primero: es rapida y no depende de la red, asi que si el enlace externo
# esta caido igual queda una copia del dia.
if [[ -n "$LOCAL_DEST" ]]; then
    mkdir -p "$LOCAL_DEST"
    sync_to "$LOCAL_DEST" "local" || true
    purge_archive "$LOCAL_DEST" "local"
else
    log "AVISO: copia local desactivada (LOCAL_DEST vacio)"
fi

# --- Copia externa ---
# Se sincroniza desde el ORIGEN, no desde la copia local, a proposito: si el
# externo dependiera de la copia local, un disco con problemas en el VPS se
# propagaria al backup de afuera -- que es exactamente contra lo que el backup
# de afuera tiene que proteger. Son dos copias independientes.
if [[ -n "$STORAGE_DEST" ]]; then
    sync_to "$STORAGE_DEST" "externo" || true
    purge_archive "$STORAGE_DEST" "externo"
else
    log "AVISO: sin STORAGE_DEST -- copia SOLO local (no protege contra perder el VPS)"
fi

log "=== Fin backup de storage $DATE -- $FAILURES falla(s) ==="
exit "$( [[ "$FAILURES" -eq 0 ]] && echo 0 || echo 1 )"
