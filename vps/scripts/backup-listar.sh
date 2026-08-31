#!/usr/bin/env bash
#
# Muestra que hay en el backup externo (OneDrive) con NOMBRES LEGIBLES.
#
# En OneDrive los nombres se ven como "a434h772uqh2l45oe4cpbpghj8/08vlg34l..."
# porque el remote esta cifrado: eso es lo que ve Microsoft, y es a proposito
# (ahi adentro hay historias clinicas y datos fiscales). Mirando a traves de
# rclone, el remote "backup-cifrado" descifra los nombres al vuelo.
#
# Uso:
#   /srv/scripts/backup-listar.sh              # resumen de todo
#   /srv/scripts/backup-listar.sh bases        # solo las bases de datos
#   /srv/scripts/backup-listar.sh storage      # solo los archivos
#   /srv/scripts/backup-listar.sh config       # solo los paquetes de config
#   /srv/scripts/backup-listar.sh storage kinetic/VanesaRodriguez   # una subruta

set -uo pipefail

REMOTE="${BACKUP_REMOTE:-backup-cifrado:}"
RCLONE_CONFIG_PATH="${RCLONE_CONFIG:-/root/.config/rclone/rclone.conf}"
RC=(--config "$RCLONE_CONFIG_PATH")

command -v rclone >/dev/null 2>&1 || { echo "Falta rclone."; exit 1; }

QUE="${1:-todo}"
SUBRUTA="${2:-}"

titulo() { printf '\n\033[1m%s\033[0m\n' "$1"; }

listar_bases() {
    titulo "BASES DE DATOS  ($REMOTE""bases)"
    local dias
    dias="$(rclone lsf "${REMOTE}bases/daily" --dirs-only "${RC[@]}" 2>/dev/null | sort)"
    if [[ -z "$dias" ]]; then echo "  (vacio)"; return; fi

    echo "  Copias diarias: $(echo "$dias" | wc -l)  --  de $(echo "$dias" | head -1 | tr -d /) a $(echo "$dias" | tail -1 | tr -d /)"
    local ultimo; ultimo="$(echo "$dias" | tail -1 | tr -d /)"
    echo
    echo "  Contenido de la mas reciente ($ultimo):"
    rclone ls "${REMOTE}bases/daily/$ultimo" "${RC[@]}" 2>/dev/null | while read -r tam nombre; do
        printf '    %8s  %s\n' "$(numfmt --to=iec "$tam" 2>/dev/null || echo "$tam")" "$nombre"
    done

    local semanas
    semanas="$(rclone lsf "${REMOTE}bases/weekly" --dirs-only "${RC[@]}" 2>/dev/null | sort | tr -d /)"
    [[ -n "$semanas" ]] && { echo; echo "  Copias semanales: $(echo "$semanas" | tr '\n' ' ')"; }
}

listar_storage() {
    titulo "ARCHIVOS DE STORAGE  ($REMOTE""storage)"
    local base="${REMOTE}storage/actual"
    [[ -n "$SUBRUTA" ]] && base="$base/$SUBRUTA"

    if [[ -n "$SUBRUTA" ]]; then
        echo "  Ruta: $SUBRUTA"
        rclone ls "$base" "${RC[@]}" 2>/dev/null | while read -r tam nombre; do
            printf '    %8s  %s\n' "$(numfmt --to=iec "$tam" 2>/dev/null || echo "$tam")" "$nombre"
        done
        return
    fi

    # Resumen por app/cliente en vez de volcar cientos de archivos
    echo "  Por app y cliente:"
    local app cliente
    for app in $(rclone lsf "$base" --dirs-only "${RC[@]}" 2>/dev/null | tr -d /); do
        for cliente in $(rclone lsf "$base/$app" --dirs-only "${RC[@]}" 2>/dev/null | tr -d /); do
            local n tot
            n="$(rclone ls "$base/$app/$cliente" "${RC[@]}" 2>/dev/null | wc -l)"
            tot="$(rclone size "$base/$app/$cliente" "${RC[@]}" --json 2>/dev/null | sed -n 's/.*"bytes":\([0-9]*\).*/\1/p')"
            printf '    %-12s %-28s %5s archivos  %8s\n' "$app" "$cliente" "$n" \
                "$(numfmt --to=iec "${tot:-0}" 2>/dev/null || echo "${tot:-0}")"
        done
    done
    echo
    echo "  (para ver los archivos de uno: $0 storage <app>/<cliente>)"

    local archivos
    archivos="$(rclone lsf "${REMOTE}storage/archivo" --dirs-only "${RC[@]}" 2>/dev/null | sort | tr -d /)"
    if [[ -n "$archivos" ]]; then
        echo
        echo "  Archivos borrados/pisados conservados por fecha:"
        echo "$archivos" | sed 's/^/    /'
    fi
}

listar_config() {
    titulo "CONFIGURACION DEL VPS  ($REMOTE""config)"
    rclone ls "${REMOTE}config" "${RC[@]}" 2>/dev/null | while read -r tam nombre; do
        printf '    %8s  %s\n' "$(numfmt --to=iec "$tam" 2>/dev/null || echo "$tam")" "$nombre"
    done
    echo
    echo "  Cada .tar.gz contiene: .env de cada cliente, secretos de Docker,"
    echo "  sitios de Nginx, crontab, reglas de UFW y estado del sistema."
    echo "  Para ver uno:  rclone cat ${REMOTE}config/<archivo> | tar -tz"
}

case "$QUE" in
    bases)   listar_bases ;;
    storage) listar_storage ;;
    config)  listar_config ;;
    todo)
        listar_bases
        listar_storage
        listar_config
        titulo "NOTA"
        echo "  Estos son los nombres reales. En la web de OneDrive se ven cifrados"
        echo "  (nombres de archivo Y de carpeta): eso es lo esperado, es lo unico"
        echo "  que ve Microsoft. Para descifrar hace falta el remote 'backup-cifrado'"
        echo "  con su password y salt."
        ;;
    *) echo "Uso: $0 [bases|storage|config|todo] [subruta]"; exit 1 ;;
esac
echo
