# Facturacion-Web — Pendientes

Lista de tareas pendientes de infraestructura para Facturacion-Web, con el detalle necesario para no depender de memoria. Complementa [`facturacion-web.md`](facturacion-web.md).

## 1. Configurar el subdominio app.frodosoft.com.ar

**Cambio de plan (17/08/2026):** en vez de servir Facturacion-Web directo en `www.frodosoft.com.ar`, se sigue el mismo esquema que ya se aplicó a Kinetic (ver `kinetic.md` y `nginx/kinetic-frodosoft.conf`): **un subdominio por app** — `app.frodosoft.com.ar` para Facturacion-Web/Frodosoft, `kinetic.frodosoft.com.ar` para Kinetic, `vetadmin.frodosoft.com.ar` para Vet-Admin — y dentro de cada subdominio, **una ruta por cliente** (`/<slug>`).

Objetivo final: `https://app.frodosoft.com.ar/<slug>` sirviendo Facturacion-Web para cada empresa, según la arquitectura multiempresa descrita en `facturacion-web.md` (sección 14) y el split de base de datos de `../plan-multiempresa-y-backups.md`.

### Pasos

1. **DNS en Cloudflare.** Igual que se hizo para `kinetic.frodosoft.com.ar`/`vetadmin.frodosoft.com.ar`: agregar un registro `CNAME` — `app.frodosoft.com.ar` → `frodosoft.com.ar`, **proxied** (nube naranja). Cloudflare termina el HTTPS del navegador y vuelve a cifrar hacia el origen (modo **Full (strict)** desde el 31/08). No hace falta certbot: el certificado de origen es wildcard `*.frodosoft.com.ar`, así que un subdominio nuevo no emite nada — ver [`../vps/servidor-base.md`](../vps/servidor-base.md) sección 4, «Alta de un subdominio nuevo».

2. **Nginx.** [`nginx/app-frodosoft.conf`](../nginx/app-frodosoft.conf), `server_name app.frodosoft.com.ar;` en `:80`. **Actualizado el 19/08**: ya no sirve `/` en la raíz — pasó a `location /<slug>/` por empresa (`/VanesaRodriguez/`, `/GreenBox/`), activado con el alta de GreenBox como segunda empresa real. Detalle completo, incluido un bug de rutas de API absolutas que hubo que corregir en el frontend antes de poder activar esto, en `../plan-multiempresa-y-backups.md` sección 2.8. Deploy: `cp`/`ln -s`/`nginx -t`/`reload` (comandos en el header del archivo). Este bloque convive con el `server_name _;` catch-all existente sin pisarlo.

3. **Confirmar.** `curl -I -H "Host: app.frodosoft.com.ar" http://127.0.0.1` debe dar `200` desde el VPS, y `https://app.frodosoft.com.ar` desde afuera una vez propagado el DNS.

Portainer/File Browser/CloudBeaver ya NO están pendientes de esto — quedaron resueltos aparte con puertos dedicados + Basic Auth (ver `../vps/servidor-base.md` sección 5); ahí sí sigue pendiente sumarles HTTPS.

## 2. Rutas por cliente (`/<slug>`) dentro de app.frodosoft.com.ar

**Superado por la decisión del 17/08** (ver `facturacion-web.md` sección 14 y `../plan-multiempresa-y-backups.md` sección 2): el diseño de esta sección (una sola app + una base compartida, con slug y guard de backend para aislar) quedó reemplazado por el **modelo Kinetic** — un stack Docker y una SQLite físicamente separada por empresa. Se deja el texto original tachado como referencia histórica; el diseño y el estado real están en `../plan-multiempresa-y-backups.md` sección 2.

- ~~Una sola aplicación y una base multiempresa (ya existe: `Emitter` en la SQLite representa a cada empresa/cliente).~~
- ~~Cada empresa tiene un **slug** único, por ejemplo `vanesarodriguez`, `latranqueraverde`.~~ El slug pasó a ser puramente un concepto de deploy (nombre de carpeta/contenedor/ruta de Nginx), no un campo en la base — no hizo falta agregarlo a `Emitter`.
- Rutas públicas: siguen siendo `app.frodosoft.com.ar/<slug>` por empresa (esto no cambió), pero cada `/<slug>/` apunta a un contenedor y una base distintos, no a un filtro dentro de la misma app.
- ~~El aislamiento real de datos entre clientes debe hacerse en el backend (autorización por `Emitter`/slug en cada request).~~ El aislamiento ahora es físico (proceso y base de datos distintos por empresa) — no hace falta ningún guard/middleware de autorización cruzada en el código.

### Estado real (post-17/08)

- Implementado en el repo `Facturacion-Web` (rama `claude/facturacion-web-repo-connection-xzikh7`): `clientes/_template/` + `clientes/VanesaRodriguez/`. Ver detalle en `../plan-multiempresa-y-backups.md` sección 2.4-2.7.
- **19/08**: alta de GreenBox (segunda empresa real, CUIT 20305716619) y activación del split `location /<slug>/` en `app-frodosoft.conf` — ver `../plan-multiempresa-y-backups.md` sección 2.8. Pendiente ejecutar en el VPS real (esta sesión no tiene acceso): redeploy de código en cada empresa **antes** de reemplazar el Nginx (orden importa, ver esa sección), más el runbook de alta de GreenBox en sí (storage, `.env`, certificado ARCA) en la sección 2.7.
- La "página de login/selector que redirija a `/<slug>`" ya no aplica tal cual — cada deploy solo sirve a su propia empresa, no hay selector cruzado dentro de una misma sesión.

## 3. Backups automáticos (cron)

Pendiente, a definir en detalle más adelante. Alcance previsto:

- Backup de la base SQLite (`sqlite3 .backup` + `PRAGMA integrity_check`, como hacía el script del servidor anterior — ver `facturacion-web.md` sección 12).
- Backup del resto del servidor (al menos `/srv/docker`, `/srv/storage`, configuración de Nginx), no solo de Facturacion-Web.
- Guardar copias **fuera del VPS** (otro storage/servidor), para que una pérdida total del VPS no destruya aplicación y backups a la vez.
- Automatizar vía cron en `/srv/scripts` + registrar el cron instalado (a diferencia del servidor anterior, donde no quedó claro si el cron viajó con la migración).

## 4. CloudBeaver — acceso a la base en producción

CloudBeaver (ver [`facturacion-web-cloudbeaver/docker-compose.yml`](facturacion-web-cloudbeaver/docker-compose.yml)) monta el volumen real `facturacion-web_sqlite_data` en **lectura/escritura**, la misma base que usa la app en producción. Tenerlo en cuenta:

- Cualquier edición manual desde CloudBeaver impacta datos reales de clientes.
- Preferir usarlo para consulta/diagnóstico; si se edita algo a mano, documentarlo.
- Cuando se implemente el punto 3 (backups), el backup de la SQLite cubre también este riesgo (se puede restaurar si algo se edita mal desde CloudBeaver).

## 5. Resumen de estado de estos pendientes

| Pendiente | Estado |
|---|---|
| DNS `app.frodosoft.com.ar` en Cloudflare | Activo (desde el 17/08) |
| Server block de Nginx para el subdominio | Activo; split por `/<slug>/` agregado el 19/08 (GreenBox) — pendiente confirmar en el VPS real, ver sección 1 |
| Slug + aislamiento backend multiempresa | Superado por el modelo Kinetic (aislamiento físico, no hace falta código de guard) — ver sección 2 |
| Split de DB (una por empresa) | Código implementado en `Facturacion-Web`; cutover de Vanesa y alta de GreenBox pendientes de ejecutar en el VPS real — ver `../plan-multiempresa-y-backups.md` secciones 2.6-2.8 |
| Cron de backups (DB + servidor) | No iniciado — se define más adelante |
| HTTPS para Portainer/File Browser/CloudBeaver | Puertos dedicados + Basic Auth ya activos; falta HTTPS (ver `../vps/servidor-base.md` sección 5) |
