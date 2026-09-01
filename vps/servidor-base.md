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
/srv/storage/frodosoft       # específico de facturacion-web (renombrado 17/08, antes "clientes")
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

Se instaló Nginx directamente en Ubuntu (no en Docker) como reverse proxy central para todos los proyectos alojados. Los contenedores **no** exponen sus puertos a Internet: Docker los publica únicamente en `127.0.0.1` y Nginx recibe las conexiones públicas.

**HTTPS de punta a punta (31/08):** Nginx escucha en **443** con un certificado Origin de Cloudflare (wildcard, 15 años) y redirige 80 → 443. Cloudflare pasa a modo **Full (strict)**, así el tramo Cloudflare→VPS deja de viajar en texto plano. El sitio catch-all (`server_name _;`) **ya no sirve la app por IP pelada** — devolvía una vía para saltear Cloudflare por completo. Detalle y runbook: [`seguridad.md`](seguridad.md).

Sitios configurados en `/etc/nginx/sites-available/` (copia versionada en [`../nginx/`](../nginx/) de este repo — ver sección 8.1):

| Sitio | Archivo de sitio | Sirve |
|---|---|---|
| `facturacion-web` | `/etc/nginx/sites-available/facturacion-web` | Facturacion-Web (`/`, `/api/`), `server_name _;` (catch-all, acceso legacy por IP directa). Hasta el 17/08 también tenía Kinetic por path (`/kinetic/<slug>/`) — se sacó al confirmarse el subdominio de Kinetic |
| `admin-tools` | `/etc/nginx/sites-available/admin-tools` | Portainer/File Browser/CloudBeaver — ver sección 5 |
| `kinetic-frodosoft` | `/etc/nginx/sites-available/kinetic-frodosoft` | Kinetic por subdominio (`kinetic.frodosoft.com.ar/<slug>/`) — ver `../proyectos/kinetic.md` |
| `vetadmin-frodosoft` | `/etc/nginx/sites-available/vetadmin-frodosoft` | Vet-Admin por subdominio (`vetadmin.frodosoft.com.ar/`) — ver `../proyectos/vet-admin.md` |
| `app-frodosoft` | `/etc/nginx/sites-available/app-frodosoft` | Facturacion-Web por subdominio (`app.frodosoft.com.ar/`) — ver `../proyectos/facturacion-web.md` |

⚠️ El archivo `facturacion-web` mezcla rutas de dos proyectos (arrastre histórico). Evaluar separarlo cuando se reordene Nginx (ver `../plan-multiempresa-y-backups.md` sección 4).

**DNS/HTTPS de los subdominios (17/08):** `kinetic.frodosoft.com.ar` y `vetadmin.frodosoft.com.ar` son CNAME a `frodosoft.com.ar` en Cloudflare, **proxied** (nube naranja). El modo SSL/TLS de Cloudflare tiene que estar en **Flexible** (Cloudflare habla con el VPS por HTTP plano en el puerto 80; si está en "Full" da error 522 porque el VPS no tiene nada escuchando en 443). `frodosoft.com.ar` y `www.frodosoft.com.ar` siguen sin proxy (DNS only) — Cloudflare avisa que eso expone la IP real; no es grave (ya está documentada acá) pero es candidato a proxyarse también cuando se arme el subdominio de Facturacion-Web.

## 5. Herramientas de administración

**Estado real (no es lo que se planeó originalmente):** Portainer, File Browser y CloudBeaver se exponen por Nginx en puertos dedicados con HTTP Basic Auth, en vez de solo por túnel SSH. Sitio: `/etc/nginx/sites-available/admin-tools`.

| Herramienta | Compose | Puerto interno (loopback) | Puerto público (Nginx + Basic Auth) |
|---|---|---|---|
| Portainer CE | [`portainer/docker-compose.yml`](portainer/docker-compose.yml) | `127.0.0.1:9443` (HTTPS autofirmado) | `8443` |
| File Browser | [`filebrowser/docker-compose.yml`](filebrowser/docker-compose.yml) | `127.0.0.1:8080` | `8081` |
| CloudBeaver (Facturacion-Web + Vet-Admin + Kinetic/VanesaRodriguez) | [`../proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](../proyectos/facturacion-web-cloudbeaver/docker-compose.yml) | `127.0.0.1:8978` | `8979` |

Usuario/contraseña de Basic Auth en `/etc/nginx/.htpasswd_admin_tools` (no está en este repo — nunca commitear ese archivo).

⚠️ **Pendiente importante:** los puertos 8443/8081/8979 sirven HTTP plano (no HTTPS), así que el usuario/contraseña de Basic Auth viaja sin cifrar. Portainer maneja Docker con privilegios equivalentes a root y File Browser ve certificados y claves privadas — hay que ponerles HTTPS (mismo mecanismo que `kinetic.frodosoft.com.ar`: subdominio + Cloudflare) antes de confiar en esta exposición a largo plazo.

⚠️ File Browser tiene acceso a todo `/srv`, incluyendo certificados, claves privadas (`.pem`) y storage de clientes. Cambiar la contraseña por defecto de File Browser (`admin`/`admin`, la de su propio login interno, distinta de la Basic Auth de Nginx) en el primer uso si no se hizo ya.

Alternativa descartada por ahora: acceso solo por túnel SSH (`ssh -L <puerto>:127.0.0.1:<puerto> root@179.198.127.11`) — más seguro pero menos cómodo; queda como opción de repliegue si el hardening de HTTPS no se hace pronto.

## 6. Seguridad y exposición actual

- SSH escucha en el puerto 22 (acceso remoto confirmado).
- **UFW está activo** (corregido 17/08 — se creía inactivo). Reglas actuales: `22`, `80`, `443`, `8443`, `8081`, `8979` permitidos desde cualquier origen (IPv4 e IPv6). Los puertos internos de cada proyecto (3007, 3008, 3010, 3011, 4000, etc.) **no** tienen regla propia — no hace falta, porque están en `127.0.0.1` y UFW ni los ve.
- Facturacion-Web y Kinetic (por path) se siguen publicando por HTTP simple en la IP pública; Kinetic y Vet-Admin ya tienen HTTPS real de cara al usuario vía sus subdominios en Cloudflare (ver sección 4).
- Los puertos internos de cada proyecto deben quedar vinculados a loopback (`127.0.0.1`), nunca expuestos directamente a Internet.
- Los secretos (`JWT_SECRET`, credenciales de base de datos, tokens, etc.) deben mantenerse en archivos `.env` en el servidor y **nunca** incluirse en documentación compartida ni en repositorios.

## 7. Pendientes generales del VPS

- Subdominio + HTTPS para Facturacion-Web (`app.frodosoft.com.ar`) — ver `../proyectos/facturacion-web-pendientes.md`.
- HTTPS para las herramientas admin (`admin-tools`, hoy HTTP plano + Basic Auth) — ver sección 5.
- Endurecer acceso SSH (autenticación por clave, deshabilitar password, fail2ban, etc.).
- 🔴 **HTTPS para las herramientas admin** (Portainer/File Browser/CloudBeaver, hoy HTTP plano + Basic Auth en claro) — es el riesgo abierto más grande, ver [`seguridad.md`](seguridad.md) sección 2.
- Endurecer SSH (clave, sin password, fail2ban) — ver [`seguridad.md`](seguridad.md) sección 3.
- Ocultar la IP real y restringir Nginx a los rangos de Cloudflare — ver [`seguridad.md`](seguridad.md) sección 4.
- Prueba de restore real desde un backup (nunca se hizo) — ver [`backups.md`](backups.md) sección 12.
- Activar los snapshots de Hostinger para poder restaurar la máquina entera — ver [`backups.md`](backups.md) sección 10.
- Desplegar el relay SMTP compartido (Mailgun) — ver sección 9.

## 8. Cómo desplegar las herramientas de este repo en el VPS

Este repo (`Infra-Notes-VPS-Hostinger`) es la fuente de verdad de los `docker-compose.yml` de las herramientas del VPS (Portainer, File Browser, CloudBeaver, relay SMTP). Clonarlo en el servidor y levantar cada herramienta desde ahí, en vez de recrear los archivos a mano:

```bash
git clone https://github.com/JP-Rev/Infra-Notes-VPS-Hostinger /srv/infra-notes
cd /srv/infra-notes/vps/portainer && docker compose up -d
cd /srv/infra-notes/vps/filebrowser && docker compose up -d
cd /srv/infra-notes/proyectos/facturacion-web-cloudbeaver && docker compose up -d
```

Para actualizar más adelante: `cd /srv/infra-notes && git pull`.

## 9. Relay SMTP compartido (Mailgun)

Contenedor Postfix (`boky/postfix`) en `/srv/docker/mail` que cualquier app del VPS puede usar para mandar mail (recuperación de contraseña, notificaciones), sin que cada una guarde sus propias credenciales de Mailgun. Dominio verificado: `mail.frodosoft.com.ar`.

Documento completo, con el detalle de cómo conectarse desde una app dentro de un contenedor Docker (no es simplemente `localhost:2525`) y el estado por app: [`mail.md`](mail.md). Compose: [`mail/docker-compose.yml`](mail/docker-compose.yml).

## 10. Backups

Tres piezas, con perfiles distintos, cada una con su script en [`scripts/`](scripts/) — todas dejan copia local en `/srv/backups` **y** copia cifrada en OneDrive:

| Qué | Script | Cómo |
|---|---|---|
| Bases SQLite (una por cliente/empresa) | `backup-databases.sh` | Snapshot consistente con la API de backup online de SQLite (no `cp`, que con WAL puede dar un archivo corrupto) + `integrity_check`; 7 diarios + 4 semanales |
| Archivos de `/srv/storage` | `backup-storage.sh` | `rclone sync` incremental con `--backup-dir`, para que un borrado no se propague al backup |
| Configuración del VPS | `backup-config.sh` | Tarball con `.env` de cada cliente, secretos, Nginx, cron, UFW |

Las bases **se descubren solas** bajo `/srv/storage/*/*/database/`: los clientes nuevos entran al backup sin que nadie edite el script.

🔴 **Regla de oro**: cualquier dato persistente de cualquier app tiene que vivir bajo `/srv/storage/<app>/`. Lo que quede afuera no se respalda. (Vet-Admin tenía su storage apuntando fuera de ese árbol por un default relativo — corregido el 28/08.)

**Para restaurar la máquina entera** no sirven estos scripts: se usan los snapshots de Hostinger, a nivel hipervisor.

✅ **Desplegado y andando desde el 28/08/2026**: los tres scripts en `/srv/scripts/`, cron diario, y copia cifrada en OneDrive (remote `backup-cifrado`, crypt sobre `onedrive-vps-backups`). Cifrado verificado — Microsoft solo ve nombres opacos.

Documento completo (instalación, configuración de rclone/OneDrive, cron, procedimiento de restore, estado del despliegue): [`backups.md`](backups.md).

⚠️ La contraseña y el salt del remote `crypt` **no están en el VPS ni en este repo** (están en el gestor de contraseñas del operador). Sin ellas, los backups de OneDrive son irrecuperables.
