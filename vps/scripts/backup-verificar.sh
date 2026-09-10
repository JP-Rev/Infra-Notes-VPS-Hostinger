#!/usr/bin/env bash
#
# Verifica que el backup se corresponda con la base viva.
# Documentacion completa: ../backups.md (seccion 9b)
#
# Instalacion en el VPS:  /srv/scripts/backup-verificar.sh
# Uso:                    /srv/scripts/backup-verificar.sh [slug]
#                         APP=frodosoft /srv/scripts/backup-verificar.sh
#
# Solo LEE: no toca ni la base de produccion ni los backups.
#
# Complementa (no reemplaza) al integrity_check que ya hace
# backup-databases.sh: ese confirma que el archivo no esta corrupto, pero no
# que su CONTENIDO sea el esperado. Esto compara fila por fila contra la base
# viva, y ademas revisa los archivos de storage.
#
# Sale con codigo 1 si encuentra algun problema, para poder usarlo en cron.

set -Eeuo pipefail

STORAGE_ROOT="${STORAGE_ROOT:-/srv/storage}"
BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
APP="${APP:-kinetic}"

# OJO: backup-storage.sh NO espeja en la raiz del destino, sino en
# "<LOCAL_DEST>/actual" (los borrados van a "<LOCAL_DEST>/archivo/<fecha>").
# Apuntar a la raiz hace que este script reporte "no hay copia de los archivos
# subidos" cuando en realidad si la hay -- paso el 10/09.
STORAGE_MIRROR="${STORAGE_MIRROR:-$BACKUP_ROOT/storage/actual}"
ONLY_SLUG="${1:-}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PROBLEMAS=0
AVISOS=0

c_ok=$'\033[32m'; c_warn=$'\033[33m'; c_err=$'\033[31m'; c_dim=$'\033[2m'; c_off=$'\033[0m'
[[ -t 1 ]] || { c_ok=""; c_warn=""; c_err=""; c_dim=""; c_off=""; }

ok()    { printf '  %sOK%s    %s\n'    "$c_ok"   "$c_off" "$*"; }
warn()  { printf '  %sAVISO%s %s\n'    "$c_warn" "$c_off" "$*"; AVISOS=$((AVISOS+1)); }
err()   { printf '  %sFALLA%s %s\n'    "$c_err"  "$c_off" "$*"; PROBLEMAS=$((PROBLEMAS+1)); }
info()  { printf '  %s      %s%s\n'    "$c_dim"  "$*"     "$c_off"; }

command -v sqlite3 >/dev/null || { echo "FATAL: falta sqlite3"; exit 1; }

# --- Backup diario mas reciente -------------------------------------------
ULTIMO_DIA="$(find "$BACKUP_ROOT/daily" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1)"
if [[ -z "$ULTIMO_DIA" ]]; then
    echo "FATAL: no hay ningun backup diario en $BACKUP_ROOT/daily"
    exit 1
fi

FECHA_BK="$(basename "$ULTIMO_DIA")"
EDAD_HS=$(( ( $(date +%s) - $(stat -c %Y "$ULTIMO_DIA") ) / 3600 ))

echo
echo "=== Verificacion de backup: $APP ==="
echo "Backup mas reciente : $FECHA_BK  (hace ${EDAD_HS}h)"
echo "Origen (produccion) : $STORAGE_ROOT/$APP"
echo

if (( EDAD_HS > 48 )); then
    echo "  ${c_err}El backup mas reciente tiene mas de 48h. Revisar el cron.${c_off}"
    PROBLEMAS=$((PROBLEMAS+1))
    echo
fi

# --- Un cliente ------------------------------------------------------------
verificar_cliente() {
    local live_db="$1"
    local rel slug label bk_gz bk_db
    rel="${live_db#"$STORAGE_ROOT"/}"      # kinetic/<slug>/database/kinetic.db
    slug="$(echo "$rel" | cut -d/ -f2)"
    label="${APP}__${slug}__$(basename "$live_db" .db)"
    bk_gz="$ULTIMO_DIA/${label}.db.gz"

    echo "--- Cliente: $slug ---"

    if [[ ! -f "$bk_gz" ]]; then
        err "no hay backup para este cliente (falta ${label}.db.gz)"
        info "esto significa que este cliente NO esta respaldado"
        echo
        return
    fi

    # 1. Descomprimir la copia (a un temporal, el backup no se toca)
    bk_db="$TMP_DIR/${label}.db"
    if ! gzip -dc "$bk_gz" > "$bk_db" 2>/dev/null; then
        err "el .gz esta corrupto, no se puede descomprimir"
        echo
        return
    fi

    # 2. Integridad de la copia
    local chk
    chk="$(sqlite3 "$bk_db" "PRAGMA integrity_check;" 2>&1 || echo "error")"
    if [[ "$chk" == "ok" ]]; then
        ok "integridad de la copia"
    else
        err "integrity_check: $chk"
        echo
        return
    fi

    # 3. Hash contra el manifiesto que dejo el backup
    if [[ -f "$ULTIMO_DIA/MANIFEST.sha256" ]]; then
        if ( cd "$ULTIMO_DIA" && sha256sum --check --quiet --ignore-missing MANIFEST.sha256 2>/dev/null ); then
            ok "hash coincide con MANIFEST.sha256"
        else
            err "el hash NO coincide con el manifiesto (archivo alterado o incompleto)"
        fi
    else
        warn "no hay MANIFEST.sha256 en el backup"
    fi

    # 4. Comparacion de filas, tabla por tabla
    #    Las tablas se leen del backup en vez de hardcodearlas, asi un cambio
    #    de schema no deja este script mintiendo en silencio.
    local tablas
    tablas="$(sqlite3 "$bk_db" \
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name;")"

    printf '\n  %-22s %10s %10s   %s\n' "TABLA" "BACKUP" "EN VIVO" "ESTADO"
    printf '  %s\n' "----------------------------------------------------------------"

    local t n_bk n_live delta atrasadas=0
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        n_bk="$(sqlite3 "$bk_db" "SELECT COUNT(*) FROM \"$t\";" 2>/dev/null || echo "?")"
        # -readonly: garantiza que ni por accidente se escriba en produccion
        n_live="$(sqlite3 -readonly "$live_db" "SELECT COUNT(*) FROM \"$t\";" 2>/dev/null || echo "?")"

        if [[ "$n_live" == "?" ]]; then
            printf '  %-22s %10s %10s   %s\n' "$t" "$n_bk" "-" "no existe en la base viva"
            AVISOS=$((AVISOS+1))
        elif [[ "$n_bk" == "$n_live" ]]; then
            printf '  %-22s %10s %10s   =\n' "$t" "$n_bk" "$n_live"
        elif (( n_bk < n_live )); then
            delta=$(( n_live - n_bk ))
            printf '  %-22s %10s %10s   +%s desde el backup\n' "$t" "$n_bk" "$n_live" "$delta"
            atrasadas=$((atrasadas+1))
        else
            delta=$(( n_bk - n_live ))
            printf '  %-22s %10s %10s   %sel backup tiene %s MAS%s\n' \
                "$t" "$n_bk" "$n_live" "$c_warn" "$delta" "$c_off"
            AVISOS=$((AVISOS+1))
        fi
    done <<< "$tablas"
    echo

    if (( atrasadas > 0 )); then
        info "filas nuevas despues del backup: normal, el backup es de las ${FECHA_BK}"
    fi

    # 5. Archivos subidos (documentos y estudios de pacientes)
    local live_up="$STORAGE_ROOT/$APP/$slug/uploads"
    local bk_up="$STORAGE_MIRROR/$APP/$slug/uploads"
    if [[ -d "$live_up" ]]; then
        local n_live_f n_bk_f
        n_live_f="$(find "$live_up" -type f 2>/dev/null | wc -l)"
        if [[ ! -d "$STORAGE_MIRROR" ]]; then
            # Distinto de "falta este cliente": no hay espejo local para NADIE.
            warn "no existe el espejo local de archivos ($STORAGE_MIRROR)"
            info "backup-storage.sh puede estar con LOCAL_DEST=\"\" (solo copia externa):"
            info "en ese caso verificar con: rclone ls backup-cifrado:storage/actual"
        elif [[ -d "$bk_up" ]]; then
            n_bk_f="$(find "$bk_up" -type f 2>/dev/null | wc -l)"
            if (( n_bk_f == n_live_f )); then
                ok "archivos subidos: $n_bk_f de $n_live_f"
            elif (( n_bk_f < n_live_f )); then
                warn "archivos subidos: $n_bk_f respaldados de $n_live_f en vivo (faltan $(( n_live_f - n_bk_f )))"
                info "si son de hoy es normal; si no, revisar backup-storage.sh"
            else
                ok "archivos subidos: $n_bk_f respaldados de $n_live_f (el backup conserva borrados)"
            fi
        elif (( n_live_f == 0 )); then
            ok "archivos subidos: no hay ninguno todavia"
        else
            err "no hay copia de los archivos subidos de este cliente ($bk_up)"
            info "la base estaria respaldada pero los documentos de pacientes NO"
        fi
    fi
    echo
}

# --- Recorrer clientes -----------------------------------------------------
encontrados=0
while IFS= read -r db; do
    [[ -n "$db" ]] || continue
    if [[ -n "$ONLY_SLUG" ]]; then
        [[ "$db" == "$STORAGE_ROOT/$APP/$ONLY_SLUG/"* ]] || continue
    fi
    encontrados=1
    verificar_cliente "$db"
done < <(find "$STORAGE_ROOT/$APP" -type f -name '*.db' -path '*/database/*' 2>/dev/null | sort)

if [[ "$encontrados" -eq 0 ]]; then
    echo "FATAL: no se encontro ninguna base viva bajo $STORAGE_ROOT/$APP"
    exit 1
fi

# --- Clientes respaldados que ya no existen en produccion -------------------
while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    b="$(basename "$f" .db.gz)"
    s="$(echo "$b" | awk -F'__' '{print $2}')"
    # Cualquier .db, no un nombre fijo: cada app usa el suyo
    # (kinetic.db, facturacion.db, ...).
    compgen -G "$STORAGE_ROOT/$APP/$s/database/*.db" >/dev/null 2>&1 || \
        echo "  ${c_dim}Nota: el backup incluye '$s', que ya no existe en produccion (cliente dado de baja?)${c_off}"
done < <(find "$ULTIMO_DIA" -maxdepth 1 -name "${APP}__*.db.gz" 2>/dev/null | sort)

echo "=================================================================="
if (( PROBLEMAS > 0 )); then
    echo "${c_err}RESULTADO: $PROBLEMAS problema(s) y $AVISOS aviso(s).${c_off}"
    echo "El backup NO es confiable como esta. Ver las lineas FALLA."
    exit 1
elif (( AVISOS > 0 )); then
    echo "${c_warn}RESULTADO: sin fallas, con $AVISOS aviso(s) para mirar.${c_off}"
else
    echo "${c_ok}RESULTADO: el backup se corresponde con produccion.${c_off}"
fi
echo
echo "Esto verifica que el backup ESTA y es COHERENTE."
echo "La unica prueba definitiva es restaurarlo: ver vps/backups.md seccion 9."
