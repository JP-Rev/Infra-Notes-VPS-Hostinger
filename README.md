# Infra Notes – VPS Hostinger

Notas y documentación técnica de la infraestructura del VPS de Hostinger, pensada para alojar **múltiples proyectos** bajo una convención común.

## Convención general del VPS

Cada proyecto alojado se ubica bajo `/srv`, siguiendo esta estructura:

```
/srv/docker/<proyecto>       # código y docker-compose.yml del proyecto
/srv/storage/<proyecto/...>  # datos persistentes fuera del código (si aplica)
/srv/backups                 # backups locales
/srv/scripts                 # scripts de administración/backup
```

Un **Nginx** instalado directamente en el sistema operativo (fuera de Docker) actúa como reverse proxy único hacia todos los proyectos. Cada contenedor publica sus puertos únicamente en `127.0.0.1` (loopback); solo Nginx expone los puertos 80/443 hacia Internet.

Esquema de dominio: **un subdominio de `frodosoft.com.ar` por app** (vía Cloudflare, proxied, modo SSL/TLS **Full (strict)** desde el 31/08), y dentro de cada subdominio, **una ruta `/<slug>` por cliente** cuando la app es multiempresa. La excepción es **Pedidos Axion**, que tiene dominio propio (`pedidosaxion.com.ar`, registrado en NIC.ar) y por lo tanto certificado Origin y snippet TLS propios: el wildcard de frodosoft no cubre otro dominio. Ver [`plan-multiempresa-y-backups.md`](plan-multiempresa-y-backups.md) y [`vps/seguridad.md`](vps/seguridad.md).

## Documentos

- [`vps/servidor-base.md`](vps/servidor-base.md) — datos base del VPS: sistema operativo, Docker, Nginx, herramientas de administración, UFW y seguridad.
- [`plan-multiempresa-y-backups.md`](plan-multiempresa-y-backups.md) — plan de trabajo activo: llevar Facturacion-Web y Vet-Admin al modelo multiempresa de Kinetic, reordenar `/srv/storage`, auditoría de Nginx y plan de backups.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) / [`proyectos/facturacion-web-pendientes.md`](proyectos/facturacion-web-pendientes.md) — Facturacion-Web: estado e infraestructura pendiente (subdominio, split de DB).
- [`proyectos/kinetic.md`](proyectos/kinetic.md) — Kinetic: modelo de referencia multiempresa (DB y stack Docker por cliente).
- [`proyectos/vet-admin.md`](proyectos/vet-admin.md) — Vet-Admin: estado actual (instancia única) y pendiente de multiempresa.
- [`proyectos/monitoreos.md`](proyectos/monitoreos.md) — Monitoreos: monitoreo semanal de lotes agrícolas (Compañía Agrícola Rivara). Un solo contenedor, PWA, fotos en disco; incluye las advertencias de SQLite (nunca bind-montear el `.db`) y la migración desde la intranet.
- [`proyectos/pedidosaxion.md`](proyectos/pedidosaxion.md) — Pedidos Axion: pedidos de la tienda/cafetería de la estación Axion (cliente de Rivara). **La excepción del VPS en dos cosas**: es la única con dominio propio (y por eso con certificado Origin y snippet TLS propios) y la única que no usa el relay de mail compartido. También la única que se usa sin cuenta.
- [`vps/mail.md`](vps/mail.md) — relay SMTP compartido (Mailgun) para que **cualquier app** del VPS mande mail (recuperación de contraseña, notificaciones). Ya lo usan las cuatro apps. Documento de referencia enlazado desde el `CLAUDE.md` de cada una.
- [`vps/correo.md`](vps/correo.md) — servidor de correo propio (poste.io) para los buzones `contacto@`, `jpreale@` y `soporte@`. **Planificado, sin desplegar.** Distinto del relay: este además recibe.
- [`vps/evolution.md`](vps/evolution.md) — Evolution API: pasarela de WhatsApp compartida para que **cualquier app** del VPS mande mensajes (recordatorios, notificaciones). Mismo esquema que el relay de mail: servicio propio + red Docker compartida.
- [`vps/seguridad.md`](vps/seguridad.md) — HTTPS de punta a punta (certificado Origin de Cloudflare) y plan de endurecimiento: herramientas admin, SSH, ocultar la IP.
- [`vps/backups.md`](vps/backups.md) — backups del VPS en tres piezas (bases SQLite por cliente, archivos de `/srv/storage`, configuración con secretos): scripts, cron, copia local + copia cifrada en OneDrive, y procedimiento de restore.

## Proyectos alojados

| Proyecto | Ruta en el VPS | Acceso público | Estado |
|---|---|---|---|
| Landing Frodosoft | `/srv/docker/frodosoft-branding/landing` | `https://www.frodosoft.com.ar/` | Sitio estático (Astro + nginx), un contenedor — ver [detalle](proyectos/landing.md) |
| Facturacion-Web | `/srv/docker/facturacion-web` | `https://app.frodosoft.com.ar/` | Operativo, un solo `Emitter` hoy, split a modelo Kinetic diseñado — ver [detalle](proyectos/facturacion-web.md) / [pendientes](proyectos/facturacion-web-pendientes.md) |
| Kinetic | `/srv/docker/kinetic` | `https://kinetic.frodosoft.com.ar/<slug>/` | Multiempresa real (DB por cliente) — ver [detalle](proyectos/kinetic.md) |
| Vet-Admin | `/srv/docker/vet-admin` | `https://vetadmin.frodosoft.com.ar/` | Instancia única, pendiente multiempresa — ver [detalle](proyectos/vet-admin.md) |
| Monitoreos | `/srv/docker/monitoreos-rivara` | `https://monitoreos.frodosoft.com.ar/` | Instancia única (Compañía Agrícola Rivara), un solo contenedor (Express sirve front + API) — ver [detalle](proyectos/monitoreos.md) |
| Pedidos Axion | `/srv/docker/pedidosaxion` | `https://pedidosaxion.com.ar/` | Instancia única (tienda/cafetería Axion, cliente de Rivara), dos contenedores (Nginx + FastAPI). **Dominio propio**, no subdominio de frodosoft — ver [detalle](proyectos/pedidosaxion.md) |

Al incorporar nuevos proyectos al VPS, documentarlos con el mismo esquema en `proyectos/<nombre-proyecto>.md` y agregarlos a esta tabla.

## Nginx

Los sitios reales de `/etc/nginx/sites-available/` tienen copia versionada en [`nginx/`](nginx/) de este repo, con instrucciones de deploy en el header de cada archivo. Ver el detalle de qué sirve cada uno en `vps/servidor-base.md` sección 4.

## Herramientas de administración

Portainer y CloudBeaver se exponen por subdominio con HTTPS vía Cloudflare, con Basic Auth como segunda capa (ver `vps/servidor-base.md` sección 5 y `vps/seguridad.md` sección 2). **File Browser se retiró el 29/10/2026**: para archivos se usa SFTP sobre SSH (`sftp://root@179.198.127.11`).

| Herramienta | Alcance | Compose | Puerto público |
|---|---|---|---|
| Portainer CE | Todo el VPS (gestión de Docker) | [`vps/portainer/docker-compose.yml`](vps/portainer/docker-compose.yml) | `portainer.frodosoft.com.ar` (HTTPS + Basic Auth) |
| CloudBeaver | Bases SQLite de las 3 apps | [`proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](proyectos/facturacion-web-cloudbeaver/docker-compose.yml) | `db.frodosoft.com.ar` (HTTPS + Basic Auth) |
| Evolution API | WhatsApp compartido por todas las apps | [`vps/evolution/docker-compose.yml`](vps/evolution/docker-compose.yml) | No se expone: sólo loopback + túnel SSH |

Instrucciones de despliegue en el VPS: ver sección 8 de [`vps/servidor-base.md`](vps/servidor-base.md).
