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

Un **Nginx** instalado directamente en el sistema operativo (fuera de Docker) actúa como reverse proxy único hacia todos los proyectos. Cada contenedor publica sus puertos únicamente en `127.0.0.1` (loopback); solo Nginx expone los puertos 80/443 hacia Internet, mediante un archivo de sitio por proyecto en `/etc/nginx/sites-available/`.

El HTTPS lo termina **Cloudflare** y el origen usa un certificado wildcard de Cloudflare: ver [`vps/https.md`](vps/https.md). No hay certbot ni Let's Encrypt.

Puertos del host en uso (todos en `127.0.0.1`): 2525 (relay de mail), 3007, 3008, 3010, 3011, 3020, 3021, 8080 (File Browser), 8978 (CloudBeaver), 9443 (Portainer). Al sumar una app, tomar el siguiente libre de la serie 30xx.

## Documentos

- [`vps/servidor-base.md`](vps/servidor-base.md) — datos base del VPS: sistema operativo, Docker, estructura de carpetas, Nginx, herramientas de administración y seguridad.
- [`vps/https.md`](vps/https.md) — cómo se sirve el HTTPS: Cloudflare, el certificado de origen wildcard, el snippet compartido y el molde de un sitio.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) — infraestructura conocida del proyecto Facturacion-Web (primer proyecto migrado al VPS).
- [`proyectos/facturacion-web-pendientes.md`](proyectos/facturacion-web-pendientes.md) — pendientes de Facturacion-Web: rutas por cliente, backups.
- [`proyectos/kinetic.md`](proyectos/kinetic.md) — Kinetic: arquitectura Docker multi-tenant, un stack por cliente.
- [`proyectos/monitoreos.md`](proyectos/monitoreos.md) — Monitoreos: un solo contenedor (front + API + SQLite), migrado desde la intranet Rivara.

## Proyectos alojados

| Proyecto | Ruta en el VPS | Puerto | Estado |
|---|---|---|---|
| Facturacion-Web | `/srv/docker/facturacion-web` | 3007 | Migrado y operativo — ver [detalle](proyectos/facturacion-web.md) |
| Facturacion-Web (Greenbox) | `/srv/docker/facturacion-web` | 3020 | Segunda instancia — sin documentar |
| Kinetic | `/srv/docker/kinetic` | 3010, 3011 | Operativo, un stack por cliente — ver [detalle](proyectos/kinetic.md) |
| Vet-Admin | `/srv/docker/vet-admin` | 3008 | Operativo — sin documentar |
| Monitoreos | `/srv/docker/monitoreos-rivara` | 3021 | En migración desde la intranet Rivara — ver [detalle](proyectos/monitoreos.md) |

Servicio compartido, no es una app: el **relay de correo** (`/srv/docker/mail`, Postfix → Mailgun, red `mail_net`, `127.0.0.1:2525` solo para probar desde el host). Las apps le hablan contenedor a contenedor por esa red — desde un contenedor, `localhost:2525` no se alcanza.

Al incorporar nuevos proyectos al VPS, documentarlos con el mismo esquema en `proyectos/<nombre-proyecto>.md` y agregarlos a esta tabla.

## Herramientas de administración

Además de las apps, este repo guarda el `docker-compose.yml` de las herramientas administrativas del VPS. Hay sitios de Nginx para varias de ellas (`admin-portainer`, `admin-filebrowser`, `admin-cloudbeaver`, `admin-tools-index`); el acceso por túnel SSH sigue funcionando igual:

| Herramienta | Alcance | Compose |
|---|---|---|
| Portainer CE | Todo el VPS (gestión de Docker) | [`vps/portainer/docker-compose.yml`](vps/portainer/docker-compose.yml) |
| File Browser | Todo `/srv` | [`vps/filebrowser/docker-compose.yml`](vps/filebrowser/docker-compose.yml) |
| CloudBeaver | Base SQLite de Facturacion-Web | [`proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](proyectos/facturacion-web-cloudbeaver/docker-compose.yml) |

Instrucciones de despliegue en el VPS: ver sección 8 de [`vps/servidor-base.md`](vps/servidor-base.md).
