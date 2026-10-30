#!/usr/bin/env bash
#
# Corre los tres backups del VPS y manda UN mail HTML con el resumen.
# Documentacion: ../backups.md seccion 8.
#
# Instalacion en el VPS:  /srv/scripts/backup-all.sh
# Cron (una sola linea):
#   15 3 * * * /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
#
# El mail sale por el relay compartido del VPS (ver ../mail.md). Ojo: los
# scripts corren en el HOST, no en un contenedor, asi que le hablan al relay
# por 127.0.0.1:2525 (el puerto publicado) y NO por la red mail_net -- esa es
# para los contenedores de las apps.

set -uo pipefail    # sin -e: si un backup falla queremos seguir y avisar igual

BACKUP_ROOT="${BACKUP_ROOT:-/srv/backups}"
SCRIPTS_DIR="${SCRIPTS_DIR:-/srv/scripts}"

RCLONE_REMOTE="${RCLONE_REMOTE:-backup-cifrado:bases}"
STORAGE_DEST="${STORAGE_DEST:-backup-cifrado:storage}"
CONFIG_DEST="${CONFIG_DEST:-backup-cifrado:config}"

MAIL_TO="${MAIL_TO:-juanpabloreale24@gmail.com}"
MAIL_FROM="${MAIL_FROM:-noreply@mail.frodosoft.com.ar}"   # TIENE que ser @mail.frodosoft.com.ar
MAIL_SMTP="${MAIL_SMTP:-127.0.0.1:2525}"
MAIL_WHEN="${MAIL_WHEN:-siempre}"     # "siempre" | "fallas"

DATE="$(date +%F)"
FECHA_LARGA="$(date '+%d/%m/%Y %H:%M')"
HOSTNAME_SHORT="$(hostname -s 2>/dev/null || hostname)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

FAILED=""
declare -A ESTADO_PASO DURACION_PASO

html_escape() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'; }

# --- Corre un backup capturando SU salida (no el log acumulado) ---
# Los scripts loguean por stderr via tee, asi que capturando stderr queda
# exactamente lo de esta corrida. Leer el archivo de log traeria tambien las
# corridas de dias anteriores.
run_step() {
    local clave="$1"; shift
    local inicio fin rc
    inicio="$(date +%s)"
    "$@" >/dev/null 2>"$WORK/$clave.out"
    rc=$?
    fin="$(date +%s)"

    DURACION_PASO[$clave]="$((fin - inicio))"
    if [[ "$rc" -eq 0 ]]; then
        ESTADO_PASO[$clave]="ok"
    else
        ESTADO_PASO[$clave]="fallo"
        FAILED="$FAILED $clave"
    fi
}

run_step bases   env RCLONE_REMOTE="$RCLONE_REMOTE" "$SCRIPTS_DIR/backup-databases.sh"
run_step storage env STORAGE_DEST="$STORAGE_DEST"   "$SCRIPTS_DIR/backup-storage.sh"
run_step config  env CONFIG_DEST="$CONFIG_DEST"     "$SCRIPTS_DIR/backup-config.sh"

# --- Nombres legibles de cada app ---
nombre_app() {
    case "$1" in
        frodosoft) echo "Facturacion-Web" ;;
        kinetic)   echo "Kinetic" ;;
        vetadmin)  echo "Vet-Admin" ;;
        *)         echo "$1" ;;
    esac
}

# --- Presenta el identificador del cliente de forma legible ---
# "27345468272_Vanesa_Rodriguez" -> "Vanesa Rodriguez" + CUIT aparte
# "vetadmin" bajo la app vetadmin  -> "instancia unica"
cliente_legible() {
    # Dos "local" separados a proposito: bash expande el lado derecho ANTES de
    # crear las variables locales, asi que "nombre=$cliente" en la misma linea
    # tomaria el $cliente del scope de afuera, no el parametro.
    local app="$1" cliente="$2" cuit=""
    local nombre="$cliente"
    if [[ "$app" == "vetadmin" && "$cliente" == "vetadmin" ]]; then
        echo "<em>instancia unica</em>"; return
    fi
    if [[ "$cliente" =~ ^([0-9]{8,13})_(.+)$ ]]; then
        cuit="${BASH_REMATCH[1]}"
        nombre="${BASH_REMATCH[2]//_/ }"
    fi
    printf '%s' "$(printf '%s' "$nombre" | html_escape)"
    [[ -n "$cuit" ]] && printf '<br><span class="sec">CUIT %s</span>' "$cuit"
}

# --- Filas de la tabla de bases, a partir de la salida real de esta corrida ---
# Lineas del tipo:  frodosoft__20305716619_GreenBox__facturacion: OK (28K)
# Contempla las dos formas que toma el log, para que una base que fallo NO
# quede fuera de la tabla (si no, se leerian 5 filas en verde y la que falto
# pasaria desapercibida):
#   <ts>  frodosoft__27345468272_Vanesa_Rodriguez__facturacion: OK (28K)
#   <ts>  ERROR: kinetic__Prueba__kinetic: fallo el snapshot de /ruta
filas_bases_html() {
    local linea msg etiqueta resto app cliente tam estado clase
    while IFS= read -r linea; do
        msg="${linea#*  }"                      # saca el timestamp inicial
        if [[ "$msg" == ERROR:* ]]; then
            resto="${msg#ERROR: }"
            etiqueta="${resto%%:*}"
            estado="FALLO"; clase="fallo"; tam="&mdash;"
        else
            etiqueta="${msg%%:*}"
            resto="${msg#*: }"
            [[ "$resto" == OK* ]] || continue
            tam="$(printf '%s' "$resto" | sed -n 's/.*(\(.*\)).*/\1/p')"
            estado="OK"; clase="ok"
        fi
        [[ "$etiqueta" == *"__"* ]] || continue

        app="${etiqueta%%__*}"
        cliente="${etiqueta#*__}"; cliente="${cliente%__*}"

        printf '<tr><td>%s</td><td>%s</td><td class="num">%s</td><td class="%s">%s</td></tr>\n' \
            "$(nombre_app "$app" | html_escape)" \
            "$(cliente_legible "$app" "$cliente")" \
            "${tam:-&mdash;}" "$clase" "$estado"
    done < <(grep -E '__' "$WORK/bases.out" 2>/dev/null | grep -v '===')
}

# --- Datos de contexto ---
DISCO_USO="$(df -h / | awk 'NR==2{print $5" usado, "$4" libres"}')"
BACKUP_TOTAL="$(du -sh "$BACKUP_ROOT" 2>/dev/null | cut -f1)"
DIARIOS="$(find "$BACKUP_ROOT/daily" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
SEMANALES="$(find "$BACKUP_ROOT/weekly" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)"
ULTIMO_DIARIO="$(find "$BACKUP_ROOT/daily" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1 | xargs -r basename)"
ARCHIVOS_STORAGE="$(find "$BACKUP_ROOT/storage/actual" -type f 2>/dev/null | wc -l)"
CONFIG_ULTIMO="$(find "$BACKUP_ROOT/config" -name 'config-*.tar.gz' -type f 2>/dev/null | sort | tail -1 | xargs -r basename)"

# --- Reinicio pendiente del sistema ---
# unattended-upgrades instala el kernel nuevo pero NO reinicia: el VPS sigue
# ejecutando el viejo hasta que alguien lo haga. Sin este aviso el sistema
# figura parchado en apt y sigue vulnerable en memoria, sin ningun sintoma.
# Se agrego a raiz de CVE-2026-98432 (30/10/2026), que es exactamente ese caso.
# Ver ../servidor-base.md, seccion de mantenimiento.
KERNEL_ACTUAL="$(uname -r)"
REBOOT_PKGS=""
if [[ -f /var/run/reboot-required ]]; then
    REBOOT_PEND=1
    REBOOT_PKGS="$(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
else
    REBOOT_PEND=0
fi

if [[ -n "$FAILED" ]]; then
    SUBJECT="[VPS Backup] FALLO -$FAILED -- $DATE"
    BANNER_CLASE="banner-fallo"; BANNER_ICONO="&#10007;"
    BANNER_TEXTO="Backups con fallas:$FAILED"
else
    SUBJECT="[VPS Backup] OK -- $DATE"
    BANNER_CLASE="banner-ok"; BANNER_ICONO="&#10003;"
    BANNER_TEXTO="Backups completados correctamente"
fi

etiqueta_paso() {
    case "$1" in
        bases)   echo "Bases de datos" ;;
        storage) echo "Archivos de storage" ;;
        config)  echo "Configuracion del VPS" ;;
    esac
}

filas_pasos_html() {
    local p
    for p in bases storage config; do
        if [[ "${ESTADO_PASO[$p]}" == "ok" ]]; then
            printf '<tr><td>%s</td><td class="ok">OK</td><td class="num">%ss</td></tr>\n' \
                "$(etiqueta_paso "$p")" "${DURACION_PASO[$p]}"
        else
            printf '<tr><td>%s</td><td class="fallo">FALLO</td><td class="num">%ss</td></tr>\n' \
                "$(etiqueta_paso "$p")" "${DURACION_PASO[$p]}"
        fi
    done
}

# Log completo solo de los pasos que fallaron: en una corrida OK no aporta y
# convierte el mail en algo que nadie lee.
logs_fallas_html() {
    local p
    [[ -n "$FAILED" ]] || return 0
    echo '<h2>Detalle de las fallas</h2>'
    for p in $FAILED; do
        printf '<h3>%s</h3><pre>' "$(etiqueta_paso "$p")"
        tail -40 "$WORK/$p.out" | html_escape
        echo '</pre>'
    done
}

# --- Cuerpo HTML ---
HTML="$WORK/cuerpo.html"
{
cat <<'CSS'
<!DOCTYPE html><html lang="es"><head><meta charset="UTF-8">
<style>
 body{margin:0;padding:24px;background:#f4f5f7;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;color:#1f2933;font-size:14px;line-height:1.5}
 .wrap{max-width:640px;margin:0 auto;background:#fff;border-radius:10px;overflow:hidden;box-shadow:0 1px 3px rgba(0,0,0,.12)}
 .banner{padding:20px 24px;color:#fff}
 .banner-ok{background:#1f8a4c}.banner-fallo{background:#c0392b}
 .banner .ico{font-size:22px;vertical-align:middle;margin-right:8px}
 .banner .txt{font-size:17px;font-weight:600;vertical-align:middle}
 .banner .sub{margin-top:6px;font-size:13px;opacity:.9}
 .cont{padding:8px 24px 24px}
 h2{font-size:13px;text-transform:uppercase;letter-spacing:.5px;color:#6b7580;margin:22px 0 8px;font-weight:600}
 h3{font-size:13px;margin:14px 0 6px;color:#c0392b}
 table{width:100%;border-collapse:collapse;font-size:13px}
 th{text-align:left;font-weight:600;color:#6b7580;font-size:11px;text-transform:uppercase;letter-spacing:.4px;padding:6px 8px;border-bottom:1px solid #e3e7eb}
 td{padding:7px 8px;border-bottom:1px solid #eef1f4}
 tr:last-child td{border-bottom:none}
 .num{text-align:right;font-variant-numeric:tabular-nums;color:#525c66}
 .ok{color:#1f8a4c;font-weight:600}
 .fallo{color:#c0392b;font-weight:700}
 .sec{color:#8b949e;font-size:11px}
 .datos td{border:none;padding:4px 8px 4px 0;vertical-align:top}
 .datos .k{color:#6b7580;width:44%}
 pre{background:#f7f8fa;border:1px solid #e3e7eb;border-radius:6px;padding:10px;font-size:11.5px;line-height:1.45;overflow-x:auto;white-space:pre-wrap;word-break:break-all;color:#333}
 .aviso{margin:16px 0 0;padding:12px 14px;background:#fff6e5;border:1px solid #f0c674;border-left:4px solid #e0a106;border-radius:6px;color:#6b4e00;font-size:13px}
 .aviso code{background:#f6e4bc;padding:1px 4px;border-radius:3px}
 .pie{margin-top:20px;padding-top:14px;border-top:1px solid #eef1f4;color:#8b949e;font-size:11.5px}
 .pie code{background:#f0f2f5;padding:1px 4px;border-radius:3px}
</style></head><body><div class="wrap">
CSS

printf '<div class="banner %s"><span class="ico">%s</span><span class="txt">%s</span><div class="sub">%s &middot; %s</div></div>\n' \
    "$BANNER_CLASE" "$BANNER_ICONO" "$BANNER_TEXTO" "$HOSTNAME_SHORT" "$FECHA_LARGA"

echo '<div class="cont">'

if [[ "$REBOOT_PEND" -eq 1 ]]; then
    printf '<div class="aviso"><b>El VPS necesita reiniciarse.</b> Se instalaron actualizaciones que no tienen efecto hasta el reinicio: si una es del kernel, el sistema figura parchado en apt y sigue ejecutando el codigo viejo en memoria. Kernel en ejecucion: <code>%s</code>.%s</div>\n' \
        "$KERNEL_ACTUAL" \
        "${REBOOT_PKGS:+ Lo piden: $(printf '%s' "$REBOOT_PKGS" | html_escape).}"
fi

echo '<h2>Resumen</h2><table><tr><th>Paso</th><th>Estado</th><th>Duracion</th></tr>'
filas_pasos_html
echo '</table>'

echo '<h2>Bases de datos respaldadas</h2><table><tr><th>App</th><th>Cliente / Empresa</th><th>Tamano</th><th>Estado</th></tr>'
filas_bases_html
echo '</table>'

echo '<h2>Archivos y configuracion</h2><table class="datos">'
printf '<tr><td class="k">Archivos en storage</td><td>%s</td></tr>\n' "$ARCHIVOS_STORAGE"
printf '<tr><td class="k">Paquete de configuracion</td><td>%s</td></tr>\n' "${CONFIG_ULTIMO:-—}"
echo '</table>'

echo '<h2>Estado del almacenamiento</h2><table class="datos">'
printf '<tr><td class="k">Disco del VPS</td><td>%s</td></tr>\n' "$DISCO_USO"
printf '<tr><td class="k">Ocupado por backups</td><td>%s</td></tr>\n' "${BACKUP_TOTAL:-—}"
printf '<tr><td class="k">Copias locales</td><td>%s diarias, %s semanales (ultima: %s)</td></tr>\n' \
    "$DIARIOS" "$SEMANALES" "${ULTIMO_DIARIO:-—}"
printf '<tr><td class="k">Copia externa</td><td>OneDrive, cifrada</td></tr>\n'
echo '</table>'

echo '<h2>Estado del sistema</h2><table class="datos">'
printf '<tr><td class="k">Kernel en ejecucion</td><td>%s</td></tr>\n' "$KERNEL_ACTUAL"
if [[ "$REBOOT_PEND" -eq 1 ]]; then
    printf '<tr><td class="k">Reinicio pendiente</td><td class="fallo">SI%s</td></tr>\n' \
        "${REBOOT_PKGS:+ &mdash; $(printf '%s' "$REBOOT_PKGS" | html_escape)}"
else
    printf '<tr><td class="k">Reinicio pendiente</td><td class="ok">no</td></tr>\n'
fi
echo '</table>'

logs_fallas_html

cat <<'PIE'
<div class="pie">
Para ver el contenido del backup externo con nombres legibles (en OneDrive se
ven cifrados a proposito): <code>/srv/scripts/backup-listar.sh</code> en el VPS.
</div>
PIE

echo '</div></div></body></html>'
} > "$HTML"

# --- Version en texto plano, para clientes que no muestran HTML ---
TXT="$WORK/cuerpo.txt"
{
    echo "Backups del VPS $HOSTNAME_SHORT -- $FECHA_LARGA"
    echo
    for p in bases storage config; do
        printf '  [%s] %-22s %ss\n' \
            "$([[ "${ESTADO_PASO[$p]}" == "ok" ]] && echo "OK   " || echo "FALLO")" \
            "$(etiqueta_paso "$p")" "${DURACION_PASO[$p]}"
    done
    echo
    echo "Bases respaldadas:"
    grep -E '__.*: OK' "$WORK/bases.out" 2>/dev/null | sed 's/^[0-9: -]*  /  /'
    echo
    echo "Archivos en storage: $ARCHIVOS_STORAGE"
    echo "Configuracion: ${CONFIG_ULTIMO:-—}"
    echo "Disco: $DISCO_USO -- backups ocupan ${BACKUP_TOTAL:-—}"
    echo "Copias locales: $DIARIOS diarias, $SEMANALES semanales (ultima: ${ULTIMO_DIARIO:-—})"
    echo "Kernel: $KERNEL_ACTUAL"
    if [[ "$REBOOT_PEND" -eq 1 ]]; then
        echo "*** EL VPS NECESITA REINICIARSE ***${REBOOT_PKGS:+ -- lo piden: $REBOOT_PKGS}"
    fi
    if [[ -n "$FAILED" ]]; then
        echo
        echo "DETALLE DE LAS FALLAS"
        for p in $FAILED; do
            echo "--- $(etiqueta_paso "$p") ---"
            tail -40 "$WORK/$p.out"
        done
    fi
} > "$TXT"

# --- Envio ---
enviar_mail() {
    local mensaje boundary
    mensaje="$WORK/mensaje.eml"
    # El boundary tiene que ser ASCII puro (RFC 2046): con un caracter acentuado
    # los clientes no separan las partes y el mail se ve roto.
    boundary="parte-$(date +%s)-$RANDOM"

    # Las dos partes van en base64: evita de raiz los problemas de SMTP con
    # lineas largas (el HTML las tiene) y con lineas que empiecen con punto.
    {
        echo "From: Backups VPS <$MAIL_FROM>"
        echo "To: $MAIL_TO"
        echo "Subject: $SUBJECT"
        echo "Date: $(date -R)"
        echo "MIME-Version: 1.0"
        echo "Content-Type: multipart/alternative; boundary=\"$boundary\""
        echo
        echo "--$boundary"
        echo "Content-Type: text/plain; charset=UTF-8"
        echo "Content-Transfer-Encoding: base64"
        echo
        base64 -w 76 "$TXT"
        echo "--$boundary"
        echo "Content-Type: text/html; charset=UTF-8"
        echo "Content-Transfer-Encoding: base64"
        echo
        base64 -w 76 "$HTML"
        echo "--$boundary--"
    } > "$mensaje"

    local verbose=()
    if [[ "${MAIL_DEBUG:-0}" == "1" ]]; then
        verbose=(--verbose)
        cp "$mensaje" "$BACKUP_ROOT/ultimo-mensaje.eml"
    fi

    # --crlf: SMTP exige fin de linea CRLF y curl no convierte los LF de Unix.
    if curl --silent --show-error "${verbose[@]}" --crlf --connect-timeout 15 --max-time 120 \
            --url "smtp://$MAIL_SMTP" \
            --mail-from "$MAIL_FROM" \
            --mail-rcpt "$MAIL_TO" \
            --upload-file "$mensaje" >/dev/null 2>>"$BACKUP_ROOT/backup-mail.log"; then
        echo "$(date '+%F %T')  Mail enviado a $MAIL_TO" >> "$BACKUP_ROOT/backup-mail.log"
    else
        # Que falle el aviso no puede tapar el resultado del backup, que ya
        # esta hecho. Se registra y se sigue.
        echo "$(date '+%F %T')  ERROR: no se pudo enviar el mail a $MAIL_TO" >> "$BACKUP_ROOT/backup-mail.log"
    fi
}

if [[ "$MAIL_WHEN" == "siempre" || -n "$FAILED" ]]; then
    enviar_mail
fi

cat "$TXT"
[[ -z "$FAILED" ]]
