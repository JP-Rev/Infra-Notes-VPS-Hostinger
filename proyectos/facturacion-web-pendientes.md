# Facturacion-Web — Pendientes

Lista de tareas pendientes de infraestructura para Facturacion-Web, con el detalle necesario para no depender de memoria. Complementa [`facturacion-web.md`](facturacion-web.md).

## 1. Configurar el subdominio app.frodosoft.com.ar

**Cambio de plan (17/08/2026):** en vez de servir Facturacion-Web directo en `www.frodosoft.com.ar`, se sigue el mismo esquema que ya se aplicó a Kinetic (ver `kinetic.md` y `nginx/kinetic-frodosoft.conf`): **un subdominio por app** — `app.frodosoft.com.ar` para Facturacion-Web/Frodosoft, `kinetic.frodosoft.com.ar` para Kinetic, `vetadmin.frodosoft.com.ar` para Vet-Admin — y dentro de cada subdominio, **una ruta por cliente** (`/<slug>`).

Objetivo final: `https://app.frodosoft.com.ar/<slug>` sirviendo Facturacion-Web para cada empresa, según la arquitectura multiempresa descrita en `facturacion-web.md` (sección 14) y el split de base de datos de `../plan-multiempresa-y-backups.md`.

### Pasos

1. **DNS en Cloudflare.** Igual que se hizo para `kinetic.frodosoft.com.ar`/`vetadmin.frodosoft.com.ar`: agregar un registro `CNAME` — `app.frodosoft.com.ar` → `frodosoft.com.ar`, **proxied** (nube naranja). Cloudflare termina el HTTPS (modo Flexible) — no hace falta certbot en el VPS para este subdominio.

2. **Nginx.** Ya está listo en este repo: [`nginx/app-frodosoft.conf`](../nginx/app-frodosoft.conf), con `server_name app.frodosoft.com.ar;` en `:80` sirviendo `/`, `/api/` y `/index.html` (no-cache) — las mismas rutas que ya usa Facturacion-Web, ahora bajo su propio subdominio. Cuando haya más de una empresa, estos `location` pasan a `location /<slug>/` como Kinetic. Deploy: `cp`/`ln -s`/`nginx -t`/`reload` (comandos en el header del archivo). Este bloque convive con el `server_name _;` catch-all existente sin pisarlo.

3. **Confirmar.** `curl -I -H "Host: app.frodosoft.com.ar" http://127.0.0.1` debe dar `200` desde el VPS, y `https://app.frodosoft.com.ar` desde afuera una vez propagado el DNS.

Portainer/File Browser/CloudBeaver ya NO están pendientes de esto — quedaron resueltos aparte con puertos dedicados + Basic Auth (ver `../vps/servidor-base.md` sección 5); ahí sí sigue pendiente sumarles HTTPS.

## 2. Rutas por cliente (`/<slug>`) dentro de app.frodosoft.com.ar

Diseño acordado (ver `facturacion-web.md` sección 14, "Arquitectura objetivo multiempresa"):

- Una sola aplicación y una base multiempresa (ya existe: `Emitter` en la SQLite representa a cada empresa/cliente) — que además se va a desglosar en una DB por empresa (ver `../plan-multiempresa-y-backups.md` sección 2).
- Cada empresa tiene un **slug** único, por ejemplo `vanesarodriguez`, `latranqueraverde`.
- Rutas públicas: `app.frodosoft.com.ar/<slug>` para cada cliente, `app.frodosoft.com.ar/admin` para administración.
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
| DNS `app.frodosoft.com.ar` en Cloudflare | No iniciado |
| Server block de Nginx para el subdominio | No iniciado — ver sección 1 |
| Slug + aislamiento backend multiempresa | No iniciado — trabajo de código en `Facturacion-Web` |
| Split de DB (una por empresa) | No iniciado — ver `../plan-multiempresa-y-backups.md` sección 2 |
| Cron de backups (DB + servidor) | No iniciado — se define más adelante |
| HTTPS para Portainer/File Browser/CloudBeaver | Puertos dedicados + Basic Auth ya activos; falta HTTPS (ver `../vps/servidor-base.md` sección 5) |
