#!/usr/bin/env bash
#
# Corre los tres backups del VPS y manda UN mail con el resumen.
# Documentacion: ../backups.md seccion 8.
#
# Instalacion en el VPS:  /srv/scripts/backup-all.sh
# Cron (una sola linea, reemplaza a las tres anteriores):
#   15 3 * * * /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
#
# El mail sale por el relay compartido del VPS (ver ../mail.md). Ojo: los
# scripts corren en el HOST, no en un contenedor, asi que le hablan al relay
# por 127.0.0.1:2525 (el puerto publicado) y NO por la red mail_net -- esa es
# para los contenedores de las apps.

set -uo pipefail    # sin -e: si un backup falla queremos seguir y avisar igual

BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
SCRIPTS_DIR="${SCRIPTS_DIR:-/srv/scripts}"

# Destinos (los mismos que se usaban en las tres lineas de cron)
RCLONE_REMOTE="${RCLONE_REMOTE:-backup-cifrado:bases}"
STORAGE_DEST="${STORAGE_DEST:-backup-cifrado:storage}"
CONFIG_DEST="${CONFIG_DEST:-backup-cifrado:config}"

# Mail
MAIL_TO="${MAIL_TO:-juanpabloreale24@gmail.com}"
MAIL_FROM="${MAIL_FROM:-noreply@mail.frodosoft.com.ar}"   # TIENE que ser @mail.frodosoft.com.ar
MAIL_SMTP="${MAIL_SMTP:-127.0.0.1:2525}"
# "siempre" manda mail en cada corrida; "fallas" solo cuando algo sale mal.
MAIL_WHEN="${MAIL_WHEN:-siempre}"

DATE="$(date +%F)"
HOSTNAME_SHORT="$(hostname -s 2>/dev/null || hostname)"
REPORT="$(mktemp)"
trap 'rm -f "$REPORT"' EXIT

FAILED=""

# --- Corre un backup y anota el resultado en el reporte ---
run_step() {
    local nombre="$1" log="$2"; shift 2
    local inicio fin rc
    inicio="$(date +%s)"

    "$@" >/dev/null 2>&1
    rc=$?

    fin="$(date +%s)"
    if [[ "$rc" -eq 0 ]]; then
        printf '  [OK]    %-14s (%ss)\n' "$nombre" "$((fin - inicio))" >> "$REPORT"
    else
        printf '  [FALLO] %-14s (%ss, codigo %s)\n' "$nombre" "$((fin - inicio))" "$rc" >> "$REPORT"
        FAILED="$FAILED $nombre"
    fi

    # Las lineas relevantes del log de ese script, para no tener que entrar al VPS
    if [[ -f "$log" ]]; then
        sed -n "/=== Inicio/,\$p" "$log" | tail -25 | sed 's/^/      /' >> "$REPORT"
    fi
    echo >> "$REPORT"
}

{
    echo "Backups del VPS $HOSTNAME_SHORT -- $DATE"
    echo
} > "$REPORT"

run_step "bases"   "$BACKUP_ROOT/backup.log" \
    env RCLONE_REMOTE="$RCLONE_REMOTE" "$SCRIPTS_DIR/backup-databases.sh"

run_step "storage" "$BACKUP_ROOT/backup-storage.log" \
    env STORAGE_DEST="$STORAGE_DEST" "$SCRIPTS_DIR/backup-storage.sh"

run_step "config"  "$BACKUP_ROOT/backup-config.log" \
    env CONFIG_DEST="$CONFIG_DEST" "$SCRIPTS_DIR/backup-config.sh"

# --- Contexto util para revisar de un vistazo ---
{
    echo "Espacio en disco:"
    df -h / | sed 's/^/  /'
    echo
    echo "Ultimos backups locales:"
    ls -1 "$BACKUP_ROOT/daily" 2>/dev/null | tail -3 | sed 's/^/  daily\//'
    ls -1 "$BACKUP_ROOT/weekly" 2>/dev/null | tail -2 | sed 's/^/  weekly\//'
    du -sh "$BACKUP_ROOT" 2>/dev/null | sed 's/^/  total: /'
} >> "$REPORT"

# --- Armar y mandar el mail ---
if [[ -n "$FAILED" ]]; then
    SUBJECT="[VPS Backup] FALLO -$FAILED -- $DATE"
    ESTADO="fallas"
else
    SUBJECT="[VPS Backup] OK -- $DATE"
    ESTADO="ok"
fi

enviar_mail() {
    local mensaje
    mensaje="$(mktemp)"
    {
        echo "From: Backups VPS <$MAIL_FROM>"
        echo "To: $MAIL_TO"
        echo "Subject: $SUBJECT"
        echo "Date: $(date -R)"
        echo "MIME-Version: 1.0"
        echo "Content-Type: text/plain; charset=UTF-8"
        echo
        # "Dot-stuffing": en SMTP una linea que sea solo "." termina el DATA.
        # Cualquier linea que empiece con punto lleva un punto extra, que el
        # receptor saca. curl no lo hace solo.
        sed 's/^\./../' "$REPORT"
    } > "$mensaje"

    # MAIL_DEBUG=1 deja el mensaje armado y el dialogo SMTP completo en
    # /srv/backups/, para diagnosticar si el envio falla.
    local verbose=()
    if [[ "${MAIL_DEBUG:-0}" == "1" ]]; then
        verbose=(--verbose)
        cp "$mensaje" "$BACKUP_ROOT/ultimo-mensaje.eml"
    fi

    # --crlf NO es opcional: SMTP exige fin de linea CRLF y curl no convierte
    # los LF de Unix. Sin esto el servidor ve todo el cuerpo como una sola
    # linea enorme y responde "500 Line too long" (pasa solo cuando el reporte
    # supera ~1000 bytes, asi que una prueba con un cuerpo corto no lo detecta).
    if curl --silent --show-error "${verbose[@]}" --crlf --connect-timeout 15 --max-time 120 \
            --url "smtp://$MAIL_SMTP" \
            --mail-from "$MAIL_FROM" \
            --mail-rcpt "$MAIL_TO" \
            --upload-file "$mensaje" >/dev/null 2>>"$BACKUP_ROOT/backup-mail.log"; then
        echo "$(date '+%F %T')  Mail enviado a $MAIL_TO ($ESTADO)" >> "$BACKUP_ROOT/backup-mail.log"
    else
        # Que falle el aviso no puede tapar el resultado del backup: se registra
        # y se sigue. El backup en si ya esta hecho.
        echo "$(date '+%F %T')  ERROR: no se pudo enviar el mail a $MAIL_TO" >> "$BACKUP_ROOT/backup-mail.log"
    fi
    rm -f "$mensaje"
}

if [[ "$MAIL_WHEN" == "siempre" || -n "$FAILED" ]]; then
    enviar_mail
fi

cat "$REPORT"
[[ -z "$FAILED" ]]
