# VPS – Datos base del servidor

Estado relevado al 13 de agosto de 2026, durante la instalación y migración de Facturacion-Web (primer proyecto alojado en este VPS).

## 1. VPS y sistema base

| Elemento | Estado / valor |
|---|---|
| Proveedor | Hostinger VPS |
| Hostname | srv1901284 |
| Sistema operativo | Ubuntu 24.04.4 LTS (Noble Numbat) |
| Kernel observado | Linux 6.8.0-137-generic x86_64 |
| Virtualización | KVM / QEMU |
| RAM | 7.8 GiB |
| Disco raíz | aprox. 96 GB ext4 |
| IP pública IPv4 | 179.198.127.11 |
| Zona horaria | America/Argentina/Buenos_Aires (-03) |
| Usuario administrativo | root |

El reloj del sistema está sincronizado mediante NTP. Docker está habilitado para iniciar con el sistema (systemd).

## 2. Estructura principal del servidor

Rutas base creadas para alojar múltiples proyectos:

```
/srv/docker
/srv/storage
/srv/storage/clientes        # específico de facturacion-web
/srv/backups
/srv/scripts
```

Convención: cada proyecto vive en `/srv/docker/<proyecto>`; los datos persistentes que no deben ir dentro del código (certificados, archivos subidos por usuarios, etc.) se guardan fuera del contenedor, típicamente bajo `/srv/storage/<proyecto o dato>`.

## 3. Docker

| Componente | Versión observada |
|---|---|
| Docker | 29.7.2 |
| Docker Compose | v5.4.0 |

Docker está habilitado mediante systemd para iniciar junto con el sistema.

## 4. Nginx (reverse proxy único del VPS)

Se instaló Nginx directamente en Ubuntu (no en Docker) como reverse proxy central para todos los proyectos alojados. Los contenedores **no** exponen sus puertos a Internet: Docker los publica únicamente en `127.0.0.1` y Nginx recibe las conexiones públicas por el puerto 80 (pendiente 443/HTTPS).

Sitios configurados en `/etc/nginx/sites-available/` (copia versionada en [`../nginx/`](../nginx/) de este repo — ver sección 8.1):

| Sitio | Archivo de sitio | Sirve |
|---|---|---|
| `facturacion-web` | `/etc/nginx/sites-available/facturacion-web` | Facturacion-Web (`/`, `/api/`) + Kinetic por path (`/kinetic/<slug>/`), todo bajo `server_name _;` (catch-all, sin dominio propio todavía) |
| `admin-tools` | `/etc/nginx/sites-available/admin-tools` | Portainer/File Browser/CloudBeaver — ver sección 5 |
| `kinetic-frodosoft` | `/etc/nginx/sites-available/kinetic-frodosoft` | Kinetic por subdominio (`kinetic.frodosoft.com.ar/<slug>/`) — ver `../proyectos/kinetic.md` |

⚠️ El archivo `facturacion-web` mezcla rutas de dos proyectos (arrastre histórico). Evaluar separarlo cuando se reordene Nginx (ver `../plan-multiempresa-y-backups.md` sección 4).

## 5. Herramientas de administración

**Estado real (no es lo que se planeó originalmente):** Portainer, File Browser y CloudBeaver se exponen por Nginx en puertos dedicados con HTTP Basic Auth, en vez de solo por túnel SSH. Sitio: `/etc/nginx/sites-available/admin-tools`.

| Herramienta | Compose | Puerto interno (loopback) | Puerto público (Nginx + Basic Auth) |
|---|---|---|---|
| Portainer CE | [`portainer/docker-compose.yml`](portainer/docker-compose.yml) | `127.0.0.1:9443` (HTTPS autofirmado) | `8443` |
| File Browser | [`filebrowser/docker-compose.yml`](filebrowser/docker-compose.yml) | `127.0.0.1:8080` | `8081` |
| CloudBeaver (Facturacion-Web) | [`../proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](../proyectos/facturacion-web-cloudbeaver/docker-compose.yml) | `127.0.0.1:8978` | `8979` |

Usuario/contraseña de Basic Auth en `/etc/nginx/.htpasswd_admin_tools` (no está en este repo — nunca commitear ese archivo).

⚠️ **Pendiente importante:** los puertos 8443/8081/8979 sirven HTTP plano (no HTTPS), así que el usuario/contraseña de Basic Auth viaja sin cifrar. Portainer maneja Docker con privilegios equivalentes a root y File Browser ve certificados y claves privadas — hay que ponerles HTTPS (mismo mecanismo que `kinetic.frodosoft.com.ar`: subdominio + Cloudflare) antes de confiar en esta exposición a largo plazo.

⚠️ File Browser tiene acceso a todo `/srv`, incluyendo certificados, claves privadas (`.pem`) y storage de clientes. Cambiar la contraseña por defecto de File Browser (`admin`/`admin`, la de su propio login interno, distinta de la Basic Auth de Nginx) en el primer uso si no se hizo ya.

Alternativa descartada por ahora: acceso solo por túnel SSH (`ssh -L <puerto>:127.0.0.1:<puerto> root@179.198.127.11`) — más seguro pero menos cómodo; queda como opción de repliegue si el hardening de HTTPS no se hace pronto.

## 6. Seguridad y exposición actual

- SSH escucha en el puerto 22 (acceso remoto confirmado).
- UFW estaba **inactivo** durante las primeras comprobaciones — pendiente de endurecer.
- Las aplicaciones se publican actualmente por HTTP en la IP pública porque todavía no hay dominio ni HTTPS configurados.
- Los puertos internos de cada proyecto deben quedar vinculados a loopback (`127.0.0.1`), nunca expuestos directamente a Internet.
- Los secretos (`JWT_SECRET`, credenciales de base de datos, tokens, etc.) deben mantenerse en archivos `.env` en el servidor y **nunca** incluirse en documentación compartida ni en repositorios.

## 7. Pendientes generales del VPS

- Configurar dominio(s) y HTTPS (por ejemplo con Let's Encrypt / certbot).
- Activar y configurar UFW (firewall).
- Endurecer acceso SSH (autenticación por clave, deshabilitar password, fail2ban, etc.).
- Establecer backups externos verificables (no solo locales en `/srv/backups`), para evitar que una pérdida total del VPS destruya aplicación y copias de seguridad a la vez.
- Cron de backups periódicos (base de datos + resto del servidor) — pendiente, ver [`../proyectos/facturacion-web-pendientes.md`](../proyectos/facturacion-web-pendientes.md).

## 8. Cómo desplegar las herramientas de este repo en el VPS

Este repo (`Infra-Notes-VPS-Hostinger`) es la fuente de verdad de los `docker-compose.yml` de las herramientas del VPS (Portainer, File Browser, CloudBeaver). Clonarlo en el servidor y levantar cada herramienta desde ahí, en vez de recrear los archivos a mano:

```bash
git clone https://github.com/JP-Rev/Infra-Notes-VPS-Hostinger /srv/infra-notes
cd /srv/infra-notes/vps/portainer && docker compose up -d
cd /srv/infra-notes/vps/filebrowser && docker compose up -d
cd /srv/infra-notes/proyectos/facturacion-web-cloudbeaver && docker compose up -d
```

Para actualizar más adelante: `cd /srv/infra-notes && git pull`.
