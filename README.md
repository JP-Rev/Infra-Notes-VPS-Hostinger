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

## Documentos

- [`vps/servidor-base.md`](vps/servidor-base.md) — datos base del VPS: sistema operativo, Docker, estructura de carpetas, Nginx, herramientas de administración y seguridad.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) — infraestructura conocida del proyecto Facturacion-Web (primer proyecto migrado al VPS).
- [`proyectos/facturacion-web-pendientes.md`](proyectos/facturacion-web-pendientes.md) — pendientes de Facturacion-Web: dominio, HTTPS, rutas por cliente, backups.
- [`vps/evolution.md`](vps/evolution.md) — Evolution API: pasarela de WhatsApp compartida por los proyectos del VPS (instancias, QR, cómo la consume una app).

## Proyectos alojados

| Proyecto | Ruta en el VPS | Estado |
|---|---|---|
| Facturacion-Web | `/srv/docker/facturacion-web` | Migrado y operativo — ver [detalle](proyectos/facturacion-web.md) |

Al incorporar nuevos proyectos al VPS, documentarlos con el mismo esquema en `proyectos/<nombre-proyecto>.md` y agregarlos a esta tabla.

## Herramientas de administración

Además de las apps, este repo guarda el `docker-compose.yml` de las herramientas administrativas del VPS. Por ahora todas se acceden **solo por túnel SSH** (sin dominio/HTTPS todavía, ver [pendientes](proyectos/facturacion-web-pendientes.md)):

| Herramienta | Alcance | Compose |
|---|---|---|
| Portainer CE | Todo el VPS (gestión de Docker) | [`vps/portainer/docker-compose.yml`](vps/portainer/docker-compose.yml) |
| File Browser | Todo `/srv` | [`vps/filebrowser/docker-compose.yml`](vps/filebrowser/docker-compose.yml) |
| CloudBeaver | Base SQLite de Facturacion-Web | [`proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](proyectos/facturacion-web-cloudbeaver/docker-compose.yml) |
| Evolution API | WhatsApp compartido por todos los proyectos | [`vps/evolution/docker-compose.yml`](vps/evolution/docker-compose.yml) |

⚠️ Antes de publicar un puerto nuevo, mirar el **reparto de puertos** en la
sección 5b de [`vps/servidor-base.md`](vps/servidor-base.md): todo va en
`127.0.0.1` y dos servicios con el mismo puerto chocan.

Instrucciones de despliegue en el VPS: ver sección 8 de [`vps/servidor-base.md`](vps/servidor-base.md).
