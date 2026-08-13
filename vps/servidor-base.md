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

Sitios configurados en `/etc/nginx/sites-available/`:

| Proyecto | Archivo de sitio |
|---|---|
| Facturacion-Web | `/etc/nginx/sites-available/facturacion-web` |

## 5. Seguridad y exposición actual

- SSH escucha en el puerto 22 (acceso remoto confirmado).
- UFW estaba **inactivo** durante las primeras comprobaciones — pendiente de endurecer.
- Las aplicaciones se publican actualmente por HTTP en la IP pública porque todavía no hay dominio ni HTTPS configurados.
- Los puertos internos de cada proyecto deben quedar vinculados a loopback (`127.0.0.1`), nunca expuestos directamente a Internet.
- Los secretos (`JWT_SECRET`, credenciales de base de datos, tokens, etc.) deben mantenerse en archivos `.env` en el servidor y **nunca** incluirse en documentación compartida ni en repositorios.

## 6. Pendientes generales del VPS

- Configurar dominio(s) y HTTPS (por ejemplo con Let's Encrypt / certbot).
- Activar y configurar UFW (firewall).
- Endurecer acceso SSH (autenticación por clave, deshabilitar password, fail2ban, etc.).
- Establecer backups externos verificables (no solo locales en `/srv/backups`), para evitar que una pérdida total del VPS destruya aplicación y copias de seguridad a la vez.
