# Facturacion-Web — Infraestructura conocida

Estado de instalación y migración al VPS al 13 de agosto de 2026. Documento de contexto para administración del proyecto o para entregar a otra IA/administrador.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para los datos generales del VPS (sistema operativo, Docker, Nginx, seguridad) y [`facturacion-web-pendientes.md`](facturacion-web-pendientes.md) para las tareas pendientes (dominio, HTTPS, rutas por cliente, backups).

## 1. Ubicación y repositorio

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/facturacion-web` |
| Repositorio Git | `JP-Rev/Facturacion-Web` (rama `main`) |
| Storage persistente de clientes | `/srv/storage/frodosoft` (renombrado el 17/08, antes `/srv/storage/clientes`) |
| Acceso público | `https://app.frodosoft.com.ar` (subdominio, desde el 17/08) + IP directa (catch-all, legacy) |

El proyecto fue migrado desde el servidor anterior mediante `rsync`. Inicialmente se excluyeron `.git`, `node_modules` y `dist`; posteriormente se recuperó el repositorio Git y se configuró acceso SSH a GitHub (alias `github-facturacion`).

## 2. Contenedores

Facturacion-Web utiliza dos contenedores Docker:

| Contenedor | Función |
|---|---|
| `facturacion_server` | Backend Node/Express/Prisma |
| `facturacion_client` | Frontend compilado, servido por Nginx dentro del contenedor |

## 3. Docker Compose

**Cambio de arquitectura (17/08/2026):** la base SQLite pasó de volumen Docker nombrado a **bind mount**, como paso previo al split multiempresa (ver `../plan-multiempresa-y-backups.md` sección 2). El backend usa `DATABASE_URL=file:/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db` y `CLIENT_STORAGE_ROOT=/srv/storage/frodosoft`.

```
server:
  bind mount unico: /srv/storage/frodosoft -> /srv/storage/frodosoft
    (cubre tanto el storage de clientes como, ahora, la base SQLite)
  puerto: 127.0.0.1:4000 -> 4000

client:
  puerto: 127.0.0.1:3007 -> 80
```

Ya no hay volumen Docker nombrado. El viejo `facturacion-web_sqlite_data` **sigue existiendo pero congelado** (no recibe más escrituras desde el 17/08) — se conserva por ahora como respaldo de la migración, no como base activa. Ver advertencias más abajo.

## 4. Base de datos SQLite

| Elemento | Valor |
|---|---|
| Ruta real en el host (activa) | `/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db` |
| Ruta dentro del contenedor `facturacion_server` | la misma (bind mount 1:1, ya no hay remapeo a `/data`) |
| ORM | Prisma |
| Volumen viejo (congelado, no usar) | `facturacion-web_sqlite_data` → `/var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db` |

Tablas: `User`, `Emitter`, `EmitterDocument`, `PointOfSale`, `Client`, `Invoice`, `InvoiceItem`, `InvoiceFile`, `Payment`, `WsaaToken`, `Product`. Al 17/08 hay un solo `Emitter` real (`Rodriguez Vanesa Raquel`, id `cmsnneq2r0000mh2kshs64kro`) — ver `../plan-multiempresa-y-backups.md` sección 2.

## 5. Storage persistente de clientes

Ruta del host: `/srv/storage/frodosoft` (renombrado el 17/08, antes `/srv/storage/clientes`; montado tal cual dentro del contenedor backend). El nombre de la subcarpeta por emisor (`27345468272_Vanesa_Rodriguez`) **no se tocó** — es probable que el backend lo calcule a partir de CUIT/nombre, no está confirmado que sea seguro renombrarlo sin revisar el código del repo `Facturacion-Web`.

Contiene material sensible: certificados y **claves privadas**, y ahora también la base de datos. Estructura actual:

```
/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/
├── certificados/
│   ├── cert.crt
│   ├── privada.pem
│   └── pedido.csr
├── comprobantes/
│   ├── FACELE_0004_00000012-20293459887-request.xml
│   ├── FACELE_0004_00000012-20293459887.xml
│   └── FACELE_0004_00000012-20293459887.json
└── database/
    └── facturacion.db          ← base SQLite activa (desde el 17/08)
```

⚠️ **No debe publicarse en GitHub.**

## 6. Nginx del proyecto

Ambos sitios llevaron `auth_basic` como parche de emergencia entre el hallazgo (backend sin autenticación propia) y la implementación de auth real (mismo día, 17/08) — ya se sacó, ver sección 15.

Dos sitios sirven Facturacion-Web ahora:

**`facturacion-web`** (`/etc/nginx/sites-available/facturacion-web`, `server_name _;` catch-all — atiende la IP pública directa. Copia versionada: [`../nginx/facturacion-web-catchall.conf`](../nginx/facturacion-web-catchall.conf). Hasta el 17/08 también tenía las rutas legacy `/kinetic/Prueba/` y `/kinetic/VanesaRodriguez/`; se sacaron una vez confirmado que `kinetic.frodosoft.com.ar` funcionaba — ver `../proyectos/kinetic.md` sección 10):

```nginx
location / {
    proxy_pass http://127.0.0.1:3007;
}
location = /index.html {
    proxy_pass http://127.0.0.1:3007/index.html;
    add_header Cache-Control "no-store, no-cache, must-revalidate, proxy-revalidate, max-age=0";
}
```

**`app-frodosoft`** (`/etc/nginx/sites-available/app-frodosoft`, `server_name app.frodosoft.com.ar;` — copia versionada en [`../nginx/app-frodosoft.conf`](../nginx/app-frodosoft.conf)): mismas rutas, bajo el subdominio propio con HTTPS vía Cloudflare (**Full (strict)** desde el 31/08; el sitio sirve en :443 con el certificado Origin). Este es el que hay que usar de acá en más; el catch-all queda como acceso legacy por IP.

⚠️ **Ya no hay `location /api/` apuntando a `127.0.0.1:4000`** (corregido 17/08): desde el split multiempresa, `server` no publica ningún puerto al host (mismo criterio que Kinetic). Todo, incluido `/api/`, va al `client` (`127.0.0.1:3007`), cuyo `nginx.conf` interno reenvía `/api/` a `server:4000` por la red interna de Docker. Un `location /api/` propio en el Nginx del host causaba `502` (le pegaba a un puerto que ya no existe) — así se detectó este bug.

## 7. CloudBeaver (acceso a la base de datos)

CloudBeaver dejó de ser exclusivo de este proyecto: el mismo contenedor cubre también Vet-Admin y el cliente `VanesaRodriguez` de Kinetic (alguien lo fue sumando fuera de esta conversación; el repo ya refleja el estado real). Compose: [`facturacion-web-cloudbeaver/docker-compose.yml`](facturacion-web-cloudbeaver/docker-compose.yml).

- Facturacion-Web: bind mount al path real (`/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database`), lectura/escritura — corregido 17/08, antes apuntaba al volumen viejo congelado.
- Vet-Admin: volumen Docker real `vet-admin_sqlite_data`, lectura/escritura.
- Kinetic (VanesaRodriguez): bind mount a `/srv/storage/kinetic/VanesaRodriguez/database`, **solo lectura**.
- Acceso: puerto dedicado + Basic Auth vía Nginx (`8979`, ver `../vps/servidor-base.md` sección 5) — ya no es solo por túnel SSH.
- Al ser lectura/escritura sobre las bases en producción (Facturacion-Web y Vet-Admin), usarlo con cuidado: cualquier edición manual impacta datos reales. Ver pendientes de backups en [`facturacion-web-pendientes.md`](facturacion-web-pendientes.md).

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
sqlite3 /srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db ".tables"
sqlite3 /srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db "PRAGMA integrity_check;"
find /srv/storage/frodosoft -maxdepth 4 -type f
nginx -t
curl -I http://127.0.0.1
curl -I http://127.0.0.1:3007
curl -I -H "Host: app.frodosoft.com.ar" http://127.0.0.1/api/clients
```

## 12. Mapa rápido

```
APP:              /srv/docker/facturacion-web
COMPOSE:          /srv/docker/facturacion-web/docker-compose.yml
SQLITE REAL:      /srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db
  (bind mount 1:1, mismo path dentro y fuera del contenedor)
SQLITE VIEJA (congelada, no usar): /var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db
STORAGE EMPRESAS: /srv/storage/frodosoft
CONTENEDORES:     facturacion_server, facturacion_client
PUERTOS INTERNOS: 127.0.0.1:4000 -> backend
                  127.0.0.1:3007 -> frontend
NGINX:            /etc/nginx/sites-available/facturacion-web (catch-all, IP directa)
                  /etc/nginx/sites-available/app-frodosoft (server_name app.frodosoft.com.ar)
GIT:              JP-Rev/Facturacion-Web, rama main
IP PÚBLICA:       179.198.127.11
DOMINIO:          https://app.frodosoft.com.ar
```

## 13. Backups heredados del servidor anterior

Antes de la migración existía un backup específico de Facturacion-Web: el script generaba un snapshot consistente de la SQLite activa mediante `sqlite3 .backup`, comprobaba `PRAGMA integrity_check`, actualizaba la copia de `data/facturacion.db` y comprimía `/srv/docker/facturacion-web` y `/srv/storage/clientes` en un archivo `.tar.zst`. Se verificó que certificados y comprobantes estaban dentro del backup.

⚠️ La configuración de backups del VPS nuevo debe revisarse/replicarse explícitamente — no debe asumirse que el cron del servidor anterior quedó instalado solo por haber migrado la aplicación.

## 14. Arquitectura objetivo multiempresa

**Decisión tomada (17/08):** modelo Kinetic — un contenedor Docker por empresa (server + client), cada uno con su propia SQLite. Con hasta ~10 empresas esperadas, el overhead de RAM no es problema, y se gana aislamiento físico real (no solo un filtro `WHERE emitterId = ...`). Diseño completo, boceto del script de migración de datos y checklist en [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) sección 2.

Dominio ya resuelto: `app.frodosoft.com.ar` (ver sección 6). Cuando haya una segunda empresa, sus rutas pasan a `app.frodosoft.com.ar/<slug>/` (como Kinetic), reservando `/admin` para administración. El aislamiento de datos entre empresas queda garantizado por tener una DB física distinta por contenedor, no solo por lógica de backend.

## 15. Advertencias críticas

- ✅ **Autenticación real implementada** (17/08): JWT en cookie httpOnly, `requireAuth` en todas las rutas `/api/*`, `keyPassword`/`smtpPassword` ya no se exponen por la API. El parche `auth_basic` de Nginx ya se sacó. Ver `../plan-multiempresa-y-backups.md` sección 0 y `CLAUDE.md` del repo `Facturacion-Web`.
- ❌ No ejecutar `docker volume rm facturacion-web_sqlite_data`: aunque ya no es la base activa, se conserva como respaldo de la migración del 17/08 hasta validar bien el nuevo esquema.
- ❌ No perder `/srv/storage/frodosoft`: allí están certificados, claves privadas, comprobantes **y ahora la base de datos activa** (`27345468272_Vanesa_Rodriguez/database/facturacion.db`).
- ❌ No subir `.env`, `privada.pem`, certificados, tickets WSAA ni secretos a GitHub.
- ⚠️ Antes de modificar `docker-compose.yml`, conservar las particularidades del VPS: loopback en puertos, bind mount único a `/srv/storage/frodosoft`.
- ✅ CloudBeaver ya apunta al bind mount nuevo (corregido 17/08) — ver sección 7.
- ⚠️ Configurar y probar backups fuera del VPS para evitar que una pérdida total del VPS destruya aplicación y copias de seguridad a la vez — ver `../plan-multiempresa-y-backups.md` sección 6.

## 16. Estado actual resumido (17/08/2026)

Facturacion-Web migrada al VPS y operativa. Cambios del 17/08: subdominio propio `app.frodosoft.com.ar` con HTTPS (Cloudflare), SQLite pasada de volumen Docker nombrado a bind mount (paso previo al split multiempresa), primer usuario admin creado (`User` estaba vacía). Diseño del split de DB a modelo Kinetic ya decidido, pendiente de implementar en el repo `Facturacion-Web`.

### Pendientes

- Implementar el split de DB a modelo Kinetic — ver `../plan-multiempresa-y-backups.md` sección 2.
- Endurecer seguridad del VPS (SSH, ver `../vps/servidor-base.md`).
- Establecer backups externos verificables.
- Confirmar si `CLIENT_STORAGE_ROOT`/nombre de subcarpeta por emisor está hardcodeado en el código antes de tocarlo más.
