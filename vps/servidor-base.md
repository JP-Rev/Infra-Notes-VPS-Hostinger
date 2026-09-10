# VPS – Datos base del servidor

Relevado al 13 de agosto de 2026, durante la instalación y migración de Facturacion-Web (primer proyecto alojado en este VPS). **Actualizado el 10 de septiembre de 2026**: desde entonces se sumaron Kinetic, Vet-Admin, una segunda instancia de Facturacion-Web, el relay de correo y Monitoreos, y el VPS pasó a servir HTTPS.

Las secciones marcadas *(sin verificar)* vienen del relevamiento de agosto y no se volvieron a comprobar.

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
/srv/docker                  # código y docker-compose.yml de cada proyecto
/srv/storage                 # datos persistentes de cada proyecto
/srv/storage/clientes        # específico de facturacion-web
/srv/backups
/srv/scripts
```

Convención de storage por app (la sigue Kinetic y la sigue Monitoreos): la base
en `/srv/storage/<app>/database/<app>.db` y los archivos subidos al lado. Es lo
que permite que el backup descubra las bases sin listarlas a mano.

Excepción conocida: **Vet-Admin y Facturacion-Web guardan la SQLite en un
volumen Docker nombrado**, no bajo `/srv/storage`. Lo que queda fuera de
`/srv/storage` no lo alcanza un backup que recorra ese árbol; hay que listarlo
aparte o migrar esas bases.

Convención: cada proyecto vive en `/srv/docker/<proyecto>`; los datos persistentes que no deben ir dentro del código (certificados, archivos subidos por usuarios, etc.) se guardan fuera del contenedor, típicamente bajo `/srv/storage/<proyecto o dato>`.

## 3. Docker

| Componente | Versión observada |
|---|---|
| Docker | 29.7.2 *(sin verificar desde agosto)* |
| Docker Compose | v5.4.0 *(sin verificar desde agosto)* |
| Nginx | 1.24.0 (Ubuntu), instalado en el host |

Docker está habilitado mediante systemd para iniciar junto con el sistema.

## 4. Nginx (reverse proxy único del VPS)

Se instaló Nginx directamente en Ubuntu (no en Docker) como reverse proxy central para todos los proyectos alojados. Los contenedores **no** exponen sus puertos a Internet: Docker los publica únicamente en `127.0.0.1` y Nginx recibe las conexiones públicas por los puertos 80 y 443.

**El HTTPS ya está resuelto** — Cloudflare adelante y un certificado de origen wildcard en el VPS. El detalle, el snippet compartido y el molde para un sitio nuevo están en [`https.md`](https.md).

Sitios enlazados en `/etc/nginx/sites-enabled/`:

| Sitio | Qué sirve |
|---|---|
| `app-frodosoft` | raíz `frodosoft.com.ar` |
| `facturacion-web` | Facturacion-Web, y los `location` por cliente de Kinetic |
| `kinetic-frodosoft` | `kinetic.frodosoft.com.ar` |
| `vetadmin-frodosoft` | `vetadmin.frodosoft.com.ar` |
| `monitoreos-frodosoft` | `monitoreos.frodosoft.com.ar` |
| `admin-portainer`, `admin-filebrowser`, `admin-cloudbeaver`, `admin-tools-index` | herramientas de administración |

Varios de esos archivos están versionados en el repo de su propia app (por ejemplo `nginx/vetadmin-frodosoft.conf` y `nginx/monitoreos-frodosoft.conf`) y se copian desde ahí; `snippets/ssl-origen.conf` dice en su cabecera que también sale de un repo, pero **no está en este** — conviene confirmar de cuál y unificarlo.

## 5. Herramientas de administración

Se agregaron herramientas administrativas de uso general para todo el VPS. Mientras no haya dominio ni HTTPS configurados, **ninguna se publica en Nginx ni en la IP pública**: se acceden únicamente por túnel SSH (decisión deliberada, documentada acá para no olvidarla).

| Herramienta | Compose | Puerto (loopback) | Acceso |
|---|---|---|---|
| Portainer CE | [`portainer/docker-compose.yml`](portainer/docker-compose.yml) | `127.0.0.1:9443` (HTTPS autofirmado) | Gestión visual de Docker (todos los proyectos del VPS) |
| File Browser | [`filebrowser/docker-compose.yml`](filebrowser/docker-compose.yml) | `127.0.0.1:8080` | Explorador de archivos con acceso a `/srv` completo |

Ejemplo de túnel para cualquiera de las dos (ajustar puerto):

```bash
ssh -L 9443:127.0.0.1:9443 root@179.198.127.11
# luego abrir https://127.0.0.1:9443 en el navegador local
```

⚠️ File Browser tiene acceso a todo `/srv`, incluyendo certificados, claves privadas (`.pem`) y storage de clientes de Facturacion-Web. Cambiar la contraseña por defecto (`admin`/`admin`) en el primer login.

CloudBeaver (base de datos de Facturacion-Web) se documenta aparte por ser específico de ese proyecto: ver [`../proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](../proyectos/facturacion-web-cloudbeaver/docker-compose.yml) y [`../proyectos/facturacion-web-pendientes.md`](../proyectos/facturacion-web-pendientes.md).

Cuando se configure el dominio (ver pendientes de Facturacion-Web), evaluar exponer estas herramientas vía Nginx con subdominio/ruta + HTTPS + auth, en lugar de depender solo del túnel SSH.

## 6. Seguridad y exposición actual

- SSH escucha en el puerto 22 (acceso remoto confirmado).
- UFW estaba **inactivo** en agosto *(sin verificar desde entonces)*. Comprobar con `ufw status`; si sigue inactivo, habilitarlo permitiendo antes 22, 80 y 443 — habilitarlo sin la regla del 22 deja afuera al administrador.
- Las aplicaciones se publican por HTTPS a través de Cloudflare (ver [`https.md`](https.md)). Los puertos de los contenedores siguen atados a loopback.
- Los puertos internos de cada proyecto deben quedar vinculados a loopback (`127.0.0.1`), nunca expuestos directamente a Internet.
- Los secretos (`JWT_SECRET`, credenciales de base de datos, tokens, etc.) deben mantenerse en archivos `.env` en el servidor y **nunca** incluirse en documentación compartida ni en repositorios.

## 7. Pendientes generales del VPS

- ~~Configurar dominio(s) y HTTPS~~ — hecho, ver [`https.md`](https.md).
- Verificar y, si corresponde, activar UFW (firewall).
- Documentar Vet-Admin y la segunda instancia de Facturacion-Web (Greenbox) con el esquema de `proyectos/`.
- Mover a `/srv/storage` las bases que todavía viven en volúmenes Docker nombrados (Vet-Admin, Facturacion-Web), para que entren en el backup sin listarlas a mano.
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
