# Facturacion-Web — Pendientes

Lista de tareas pendientes de infraestructura para Facturacion-Web, con el detalle necesario para no depender de memoria. Complementa [`facturacion-web.md`](facturacion-web.md).

## 1. Configurar el dominio www.frodosoft.com.ar — RESUELTO, pero no así

> **Resuelto en septiembre de 2026, con otro esquema.** El dominio está en
> Cloudflare y el HTTPS lo termina Cloudflare, con un certificado de origen
> wildcard en el VPS: **no se usó certbot ni Let's Encrypt**. Ver
> [`../vps/https.md`](../vps/https.md). Lo que sigue se conserva como registro
> del plan original.

Objetivo final: `https://www.frodosoft.com.ar` sirviendo Facturacion-Web, con rutas por cliente (`/cliente1`, `/cliente2`, ...) según la arquitectura multiempresa descrita en `facturacion-web.md` (sección 13).

### Pasos

1. **DNS.** En el proveedor donde está registrado `frodosoft.com.ar`, crear los registros:
   - `A` — `frodosoft.com.ar` → `179.198.127.11`
   - `A` — `www.frodosoft.com.ar` → `179.198.127.11`

   Verificar propagación antes de seguir: `dig +short www.frodosoft.com.ar` debe devolver `179.198.127.11`.

2. **Actualizar el `server_name` de Nginx.** En `/etc/nginx/sites-available/facturacion-web`, agregar el dominio:

   ```nginx
   server_name www.frodosoft.com.ar frodosoft.com.ar;
   ```

   `nginx -t` y `systemctl reload nginx`.

3. **HTTPS con Let's Encrypt (certbot).**

   ```bash
   apt install certbot python3-certbot-nginx
   certbot --nginx -d www.frodosoft.com.ar -d frodosoft.com.ar
   ```

   `certbot` edita el sitio de Nginx automáticamente para servir HTTPS y redirigir HTTP → HTTPS, y deja instalada la renovación automática (`certbot renew` vía systemd timer — comprobar con `systemctl list-timers | grep certbot`).

4. **Confirmar.** `curl -I https://www.frodosoft.com.ar` debe dar `200`, con certificado válido.

Una vez con dominio y HTTPS activos, reevaluar si Portainer/File Browser/CloudBeaver pasan de "solo túnel SSH" a exponerse vía Nginx (subdominio o ruta, con autenticación).

## 2. Rutas por cliente (`/cliente1`, `/cliente2`, ...)

Diseño acordado (ver `facturacion-web.md` sección 13, "Arquitectura objetivo multiempresa"):

- Una sola aplicación y una base multiempresa (ya existe: `Emitter` en la SQLite representa a cada empresa/cliente).
- Cada empresa tiene un **slug** único, por ejemplo `vanesarodriguez`, `latranqueraverde`.
- Rutas públicas: `www.frodosoft.com.ar/<slug>` para cada cliente, `www.frodosoft.com.ar/admin` para administración.
- **Nginx no necesita config por cliente**: todas esas rutas caen en la misma SPA React (`location /` ya cubre cualquier subruta), que resuelve el slug en el frontend.
- El aislamiento real de datos entre clientes **debe hacerse en el backend** (autorización por `Emitter`/slug en cada request), no solo ocultando rutas en el frontend.

### Pendiente concreto

- Definir el campo `slug` en `Emitter` (si no existe todavía) y garantizar que sea único.
- Middleware/guard en el backend que resuelva el slug de la URL y valide que el usuario autenticado pertenece a ese `Emitter` antes de servir cualquier dato.
- Página de login/selector que redirija a `/<slug>` según el emisor del usuario.
- Esto es trabajo de aplicación (código), no de infraestructura del VPS — se resuelve en el repo `JP-Rev/Facturacion-Web`, no en este.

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
| DNS + dominio www.frodosoft.com.ar | Hecho (Cloudflare) |
| HTTPS | Hecho, pero con certificado de origen de Cloudflare y no con certbot — ver [`../vps/https.md`](../vps/https.md) |
| Slug + aislamiento backend multiempresa | No iniciado — trabajo de código en `Facturacion-Web` |
| Cron de backups (DB + servidor) | No iniciado — se define más adelante |
| Exponer Portainer/File Browser/CloudBeaver vía Nginx | Hay sitios `admin-*` en `sites-enabled` — revisar qué autenticación tienen |
