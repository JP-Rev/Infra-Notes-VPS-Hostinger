# Facturacion-Web — Infraestructura conocida

Estado de instalación y migración al VPS al 13 de agosto de 2026. Documento de contexto para administración del proyecto o para entregar a otra IA/administrador.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para los datos generales del VPS (sistema operativo, Docker, Nginx, seguridad) y [`facturacion-web-pendientes.md`](facturacion-web-pendientes.md) para las tareas pendientes (dominio, HTTPS, rutas por cliente, backups).

## 1. Ubicación y repositorio

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/facturacion-web` |
| Repositorio Git | `JP-Rev/Facturacion-Web` (rama `main`) |
| Storage persistente de clientes | `/srv/storage/clientes` |

El proyecto fue migrado desde el servidor anterior mediante `rsync`. Inicialmente se excluyeron `.git`, `node_modules` y `dist`; posteriormente se recuperó el repositorio Git y se configuró acceso SSH a GitHub (alias `github-facturacion`).

## 2. Contenedores

Facturacion-Web utiliza dos contenedores Docker:

| Contenedor | Función |
|---|---|
| `facturacion_server` | Backend Node/Express/Prisma |
| `facturacion_client` | Frontend compilado, servido por Nginx dentro del contenedor |

## 3. Docker Compose

El backend usa `DATABASE_URL=file:/data/facturacion.db` y `CLIENT_STORAGE_ROOT=/srv/storage/clientes`. La base SQLite se monta mediante un volumen Docker **nombrado**; el storage de clientes se monta mediante **bind mount**.

```
server:
  volumen SQLite: facturacion-web_sqlite_data -> /data
  storage clientes: /srv/storage/clientes -> /srv/storage/clientes
  puerto: 127.0.0.1:4000 -> 4000

client:
  puerto: 127.0.0.1:3007 -> 80

volumen:
  facturacion-web_sqlite_data
  external: true
```

> **Importante:** `external: true` es crítico — el volumen SQLite ya existía y contiene la base migrada. No debe eliminarse ni recrearse accidentalmente (ver advertencias más abajo).

## 4. Base de datos SQLite

| Elemento | Valor |
|---|---|
| Ruta real en el host | `/var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db` |
| Ruta dentro del contenedor `facturacion_server` | `/data/facturacion.db` |
| ORM | Prisma (`file:/data/facturacion.db`) |

Tablas: `User`, `Emitter`, `EmitterDocument`, `PointOfSale`, `Client`, `Invoice`, `InvoiceItem`, `InvoiceFile`, `Payment`, `WsaaToken`, `Product`.

La base fue migrada mediante un snapshot SQLite consistente y se comprobó con `PRAGMA integrity_check; = ok`. En una comprobación posterior existían registros en `Emitter`, `PointOfSale`, `Client`, `Product`, `Invoice`, `InvoiceItem`, `InvoiceFile` y `WsaaToken`. `User` y algunas otras tablas estaban vacías en ese momento.

## 5. Storage persistente de clientes

Ruta del host: `/srv/storage/clientes` (montada tal cual dentro del contenedor backend).

Contiene material sensible: certificados y **claves privadas**. Ejemplo de estructura migrada:

```
/srv/storage/clientes/27345468272_Vanesa_Rodriguez/
├── certificados/
│   ├── cert.crt
│   ├── privada.pem
│   └── pedido.csr
└── comprobantes/
    ├── FACELE_0004_00000012-20293459887-request.xml
    ├── FACELE_0004_00000012-20293459887.xml
    └── FACELE_0004_00000012-20293459887.json
```

⚠️ **No debe publicarse en GitHub.**

## 6. Nginx del proyecto

Archivo de sitio: `/etc/nginx/sites-available/facturacion-web`

```nginx
location /api/ {
    proxy_pass http://127.0.0.1:4000;
}
location / {
    proxy_pass http://127.0.0.1:3007;
}
location = /index.html {
    proxy_pass http://127.0.0.1:3007/index.html;
    add_header Cache-Control "no-store, no-cache, must-revalidate, proxy-revalidate, max-age=0";
}
```

`/api/` se envía al backend (`127.0.0.1:4000`), `/` se envía al frontend (`127.0.0.1:3007`), e `/index.html` se sirve con cabeceras no-cache para reducir problemas de assets antiguos después de un despliegue.

## 7. CloudBeaver (acceso a la base de datos)

Se agregó CloudBeaver como cliente web de base de datos, exclusivo para este proyecto. Compose: [`facturacion-web-cloudbeaver/docker-compose.yml`](facturacion-web-cloudbeaver/docker-compose.yml).

- Monta el volumen Docker **real** `facturacion-web_sqlite_data` (el mismo que usa `facturacion_server`/Prisma), en lectura/escritura — no es una copia.
- Dentro del contenedor de CloudBeaver el archivo queda en `/db/facturacion-web/facturacion.db`.
- Acceso **solo por túnel SSH** (mismo criterio que Portainer/File Browser, ver `../vps/servidor-base.md`): `ssh -L 8978:127.0.0.1:8978 root@179.198.127.11` y luego `http://127.0.0.1:8978`.
- Al ser lectura/escritura sobre la base en producción, usarlo con cuidado: cualquier edición manual impacta datos reales. Ver pendientes de backups en [`facturacion-web-pendientes.md`](facturacion-web-pendientes.md).

## 8. Comprobaciones realizadas (post-migración)

- Frontend directo `http://127.0.0.1:3007` → HTTP 200.
- Backend directo `http://127.0.0.1:4000` → Express responde; `/` raíz da 404 (esperado, no existe esa ruta).
- Reverse proxy `http://127.0.0.1` → HTTP 200.
- Asset Vite comprobado con `Content-Type: application/javascript`.
- `/api/clients` → HTTP 200 con datos reales de SQLite.
- `docker compose logs` mostró Prisma conectado a `file:/data/facturacion.db` y API escuchando en el puerto 4000.

## 9. Problema de caché/MIME resuelto

Tras un `git pull` y rebuild apareció en el navegador: *"Expected a JavaScript-or-Wasm module script but the server responded with a MIME type of text/html"*. Causa: un `index.html`/asset antiguo cacheado (el contenedor nuevo generaba un asset Vite con hash distinto, pero se servía correctamente). Solución: se agregó `no-cache` para `/index.html` en Nginx, manteniendo `location /` hacia el frontend.

## 10. Flujo de actualización de la aplicación

El `docker-compose.yml` tiene cambios específicos del VPS que no necesariamente existen en GitHub (puertos limitados a `127.0.0.1` y volumen SQLite `external`). Antes de un pull se usa `git stash` para preservarlos.

```bash
cd /srv/docker/facturacion-web
git status
git stash push -m "config VPS" -- docker-compose.yml
git pull origin main
git stash pop
docker compose config
docker compose up -d --build
```

Después de cada actualización conviene verificar `docker compose ps`, logs del server y frontend, `/api/clients` y un asset JavaScript.

## 11. Comandos de diagnóstico recomendados

```bash
cd /srv/docker/facturacion-web
docker compose config
docker compose ps
docker compose logs --tail=200 server
docker compose logs --tail=100 client
docker inspect facturacion_server --format '{{range .Mounts}}{{println .Type "|" .Name "|" .Source "->" .Destination}}{{end}}'
sqlite3 /var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db ".tables"
sqlite3 /var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db "PRAGMA integrity_check;"
find /srv/storage/clientes -maxdepth 4 -type f
nginx -t
curl -I http://127.0.0.1
curl -I http://127.0.0.1:3007
curl -i http://127.0.0.1/api/clients
```

## 12. Mapa rápido

```
APP:              /srv/docker/facturacion-web
COMPOSE:          /srv/docker/facturacion-web/docker-compose.yml
SQLITE REAL:      /var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db
  contenedor:     /data/facturacion.db
STORAGE EMPRESAS: /srv/storage/clientes
CONTENEDORES:     facturacion_server, facturacion_client
PUERTOS INTERNOS: 127.0.0.1:4000 -> backend
                  127.0.0.1:3007 -> frontend
NGINX:            /etc/nginx/sites-available/facturacion-web (público: puerto 80)
GIT:              JP-Rev/Facturacion-Web, rama main
IP PÚBLICA:       179.198.127.11
```

## 13. Backups heredados del servidor anterior

Antes de la migración existía un backup específico de Facturacion-Web: el script generaba un snapshot consistente de la SQLite activa mediante `sqlite3 .backup`, comprobaba `PRAGMA integrity_check`, actualizaba la copia de `data/facturacion.db` y comprimía `/srv/docker/facturacion-web` y `/srv/storage/clientes` en un archivo `.tar.zst`. Se verificó que certificados y comprobantes estaban dentro del backup.

⚠️ La configuración de backups del VPS nuevo debe revisarse/replicarse explícitamente — no debe asumirse que el cron del servidor anterior quedó instalado solo por haber migrado la aplicación.

## 14. Arquitectura objetivo multiempresa

Intención futura: usar un dominio propio (ej. `frodosoft.com.ar`) y dar acceso a cada empresa mediante rutas como `/vanesarodriguez` o `/latranqueraverde`, reservando `/admin` para administración.

- Una sola aplicación, una base multiempresa.
- Slug único por empresa/emisor.
- Autorización en backend para impedir acceso cruzado entre empresas (el aislamiento de datos debe hacerse en backend, no solamente en la interfaz).
- Nginx no necesitaría configuración individual por cliente: todas esas rutas pueden ir a la SPA React, que resuelve el slug.

## 15. Advertencias críticas

- ❌ No ejecutar `docker compose down -v` ni `docker volume rm facturacion-web_sqlite_data`: podría borrar la base de datos.
- ❌ No reemplazar la SQLite activa por `/srv/docker/facturacion-web/data/facturacion.db` sin comprobar qué copia es la vigente.
- ❌ No perder `/srv/storage/clientes`: allí están certificados, claves privadas y comprobantes persistentes.
- ❌ No subir `.env`, `privada.pem`, certificados, tickets WSAA ni secretos a GitHub.
- ⚠️ Antes de modificar `docker-compose.yml`, conservar las particularidades del VPS: loopback en puertos y volumen `external`.
- ⚠️ Configurar y probar backups fuera del VPS para evitar que una pérdida total del VPS destruya aplicación y copias de seguridad a la vez.

## 16. Estado actual resumido (13/08/2026)

Facturacion-Web está migrada al VPS, los dos contenedores están operativos, la SQLite migrada es visible desde Prisma, `/srv/storage/clientes` está montado dentro del backend, Nginx sirve el frontend y enruta `/api` al backend, y el `git pull` desde GitHub funciona. El problema de caché de assets fue diagnosticado y corregido.

### Pendientes

- Configurar dominio y HTTPS.
- Endurecer seguridad del VPS.
- Establecer backups externos verificables.
- Desarrollar autenticación/aislamiento multiempresa.
