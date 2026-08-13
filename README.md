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

- [`vps/servidor-base.md`](vps/servidor-base.md) — datos base del VPS: sistema operativo, Docker, estructura de carpetas, Nginx y seguridad.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) — infraestructura conocida del proyecto Facturacion-Web (primer proyecto migrado al VPS).

## Proyectos alojados

| Proyecto | Ruta en el VPS | Estado |
|---|---|---|
| Facturacion-Web | `/srv/docker/facturacion-web` | Migrado y operativo — ver [detalle](proyectos/facturacion-web.md) |

Al incorporar nuevos proyectos al VPS, documentarlos con el mismo esquema en `proyectos/<nombre-proyecto>.md` y agregarlos a esta tabla.
