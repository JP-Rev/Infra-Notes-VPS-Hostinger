# Kinetic — Infraestructura y Deploy

Estado al 16 de agosto de 2026. Documento de contexto para administración del proyecto o para entregar a otra IA/administrador.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS.

## 1. Qué es Kinetic

Sistema de gestión para consultorios de kinesiología. Maneja pacientes, sesiones, historia clínica, turnos, tratamientos ART y documentos.

Es **multi-tenant**: el mismo código sirve a múltiples consultorios (clientes), cada uno con su propia base de datos SQLite aislada. Cada cliente corre como un stack Docker independiente.

## 2. Ubicación y repositorio

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/kinetic` |
| Repositorio Git | `JP-Rev/Kinetic` |
| Rama principal | `main` |
| Storage persistente por cliente | `/srv/storage/kinetic/<slug>/` |

## 3. Stack tecnológico

| Capa | Tecnología |
|---|---|
| Frontend | React 18 + Vite + Tailwind CSS |
| Backend | Node.js 20 + Express + Prisma ORM |
| Base de datos | SQLite (una por cliente) |
| Contenedores | Docker Compose (dos contenedores por cliente) |
| Reverse proxy | Nginx (host) |

## 4. Arquitectura: dos contenedores por cliente

Cada cliente tiene su propio stack Docker con dos contenedores:

| Contenedor | Función |
|---|---|
| `kinetic_<slug>_client` | Nginx sirve el build de React + proxea `/api/` al server |
| `kinetic_<slug>_server` | Node.js/Express + Prisma. Solo accesible dentro de la red Docker interna |

El server **nunca se expone al host**. Solo el client Nginx sale al exterior con su puerto asignado.

## 5. Flujo de un request

```
Browser → https://kinetic.frodosoft.com.ar/VanesaRodriguez/api/patients
  → Cloudflare (HTTPS) → VPS puerto 443 (HTTPS, certificado Origin) → Nginx
    → Nginx host, sitio kinetic-frodosoft (server_name kinetic.frodosoft.com.ar)
      → location /VanesaRodriguez/ (stripea el prefijo con trailing slash) → 127.0.0.1:3010/api/patients
        → kinetic_vr_client (Nginx, puerto interno 80) → location /api/ → kinetic_vr_server:4000
          → Express → SQLite /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db
```

**Clave del stripeo de path**: el `proxy_pass` del Nginx host usa trailing slash (`http://127.0.0.1:3010/`). Esto hace que Nginx quite el prefijo `/VanesaRodriguez/` antes de pasarlo al contenedor. Sin el trailing slash, el path completo llegaría al contenedor Nginx y las rutas `/api/` no matchearían.

**Historial (hasta el 17/08/2026):** antes de tener subdominio propio, se accedía por `https://frodosoft.com.ar/kinetic/VanesaRodriguez/` (rutas `/kinetic/<slug>/` dentro del sitio catch-all compartido con Facturacion-Web). Esas rutas se sacaron del todo una vez que `kinetic.frodosoft.com.ar` quedó andando — ver sección 10.

## 6. Estructura del proyecto

```
/srv/docker/kinetic/
├── client/
│   ├── Dockerfile          ← build Vite → Nginx sirve dist/
│   ├── nginx.conf          ← sirve SPA, proxea /api/ al server
│   └── src/                ← código React
├── server/
│   ├── Dockerfile          ← Node, genera Prisma en build, migrate deploy al arrancar
│   ├── src/app.js          ← Express API (sin static serving — eso es el client container)
│   ├── src/index.js        ← entry point: migrate deploy → createApp()
│   └── prisma/schema.prisma
├── clientes/
│   ├── _template/
│   │   └── docker-compose.yml   ← copiar para nuevo cliente
│   └── VanesaRodriguez/
│       ├── docker-compose.yml
│       └── .env                 ← gitignoreado
└── package.json                 ← workspace raíz (npm workspaces: client + server)
```

## 7. Storage persistente

```
/srv/storage/kinetic/
└── VanesaRodriguez/
    ├── database/kinetic.db    ← SQLite del cliente
    └── uploads/               ← archivos subidos (PDFs, imágenes de estudios)
```

Cada cliente tiene su propio directorio. Montar como bind mount en el server container.

## 8. Variables de entorno por cliente

Archivo: `clientes/<slug>/.env` (gitignoreado, no commitear)

| Variable | Ejemplo |
|---|---|
| `NODE_ENV` | `production` |
| `PORT` | `4000` (siempre 4000 dentro del contenedor) |
| `CLIENT_ORIGIN` | `https://frodosoft.com.ar` |
| `DATABASE_URL` | `file:/srv/storage/kinetic/VanesaRodriguez/database/kinetic.db` |
| `STORAGE_ROOT` | `/srv/storage/kinetic` |
| `STORAGE_CLIENT` | `VanesaRodriguez` |
| `JWT_SECRET` | `openssl rand -hex 32` — **obligatorio y distinto por cliente** |

`APP_BASE_PATH` ya **no existe** — el stripeo de path lo hace Nginx, no Express.

`APP_PASSWORD` **tampoco existe más** desde el 23/08 — ver sección 8b.

## 8b. Autenticación: usuarios reales (cambio del 23/08/2026)

Kinetic usaba **una sola contraseña compartida por consultorio** (`APP_PASSWORD` en el `.env`, sin tabla de usuarios ni email de nadie). Se migró al mismo modelo que Vet-Admin y Facturacion-Web:

- Tabla `User` (email único + `passwordHash` bcrypt), sesión JWT en cookie httpOnly `kinetic_token`.
- `JWT_SECRET` es obligatorio: si falta, el server **no arranca**. Es deliberado — el guard anterior tenía `if (!APP_PASSWORD) return next()`, o sea que un `.env` sin esa variable dejaba toda la API abierta (fallaba "hacia abierto").
- Recuperación de contraseña por mail vía el relay SMTP compartido (ver [`../vps/mail.md`](../vps/mail.md)). Requiere que el contenedor `server` esté en la red `mail_net`; ya viene en los `docker-compose.yml` de los clientes y en `_template/`.

⚠️ **Al desplegar esto en un cliente existente, o al dar de alta uno nuevo, no hay ningún usuario y nadie puede entrar.** Hay que crear el primero a mano:

```bash
cd /srv/docker/kinetic/clientes/<slug>
docker compose exec server node server/scripts/createUser.js "email@dominio.com" "contrasena" "Nombre Apellido"
```

El `WORKDIR` del contenedor es `/app` pero el código vive en `/app/server/`, así que la ruta es `server/scripts/createUser.js` — con `scripts/createUser.js` da `MODULE_NOT_FOUND`.

Ver qué usuarios existen (primer paso cuando "no llega el mail de recuperación": casi siempre el email tipeado no coincide con el guardado):

```bash
docker exec kinetic_<slug>_server node -e "
import('@prisma/client').then(async ({ PrismaClient }) => {
  const prisma = new PrismaClient()
  console.log(JSON.stringify(await prisma.user.findMany({ select: { email: true, active: true } }), null, 2))
  await prisma.\$disconnect()
})
"
```

`/api/auth/forgot-password` responde `{ok:true}` siempre (exista o no el email, para no filtrar qué direcciones están registradas), pero **sí deja rastro en el log del server** — ahí está el diagnóstico real:

```bash
docker logs kinetic_<slug>_server --tail 30 | grep forgot-password
```

## 9. Docker Compose por cliente

```
server:
  build context: /srv/docker/kinetic  (raíz del repo)
  dockerfile:    server/Dockerfile
  bind mount:    /srv/storage/kinetic/<slug> → /srv/storage/kinetic/<slug>
  redes:         interna (sin puerto expuesto al host)
                 + mail_net (external) ← para el relay SMTP

client:
  build context: /srv/docker/kinetic/client
  dockerfile:    client/Dockerfile
  puerto:        127.0.0.1:<PORT>:80
  red:           misma red interna que server
```

`mail_net` es **external**: la comparten todas las apps del VPS y se creó una sola vez a mano (`docker network create mail_net`). No la administra ningún compose. Sin ella el server de Kinetic no puede mandar el mail de recuperación de contraseña.

## 10. Nginx del host

Archivo: `/etc/nginx/sites-available/kinetic-frodosoft` (`server_name kinetic.frodosoft.com.ar;`, redirige :80 → :443 y sirve en :443 con el certificado Origin; Cloudflare en **Full (strict)** desde el 31/08). Copia versionada: [`../nginx/kinetic-frodosoft.conf`](../nginx/kinetic-frodosoft.conf).

Un `location` por cliente. **Trailing slash en proxy_pass** es obligatorio para stripear el prefijo:

```nginx
# VanesaRodriguez — puerto 3010
location /VanesaRodriguez/ {
    proxy_pass http://127.0.0.1:3010/;   # <-- trailing slash stripea el prefijo
    proxy_http_version 1.1;
    proxy_set_header Host              $host;
    proxy_set_header X-Real-IP         $remote_addr;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_connect_timeout 60s;
    proxy_send_timeout    300s;
    proxy_read_timeout    300s;
    client_max_body_size  50M;
}
```

**Historial:** hasta el 17/08/2026 el `location` de cada cliente vivía en el sitio catch-all `facturacion-web` (`/etc/nginx/sites-available/facturacion-web`, `server_name _;`) bajo el prefijo `/kinetic/<slug>/`. Ese sitio se usaba porque todavía no existía el subdominio propio. Una vez confirmado que `kinetic.frodosoft.com.ar` funcionaba, se sacaron esos dos `location /kinetic/Prueba/` y `/kinetic/VanesaRodriguez/` del sitio `facturacion-web` (quedaba redundante y confuso tener las mismas apps accesibles por dos rutas distintas) — ver `../nginx/facturacion-web-catchall.conf` para el estado actual de ese sitio.

## 10b. PWA / Service Worker — la trampa del subpath

Desde el 22/08 la app es una PWA instalable (`vite-plugin-pwa` + Workbox). Como **cada cliente se sirve bajo su propio subpath**, hay una trampa que ya causó un incidente y va a repetirse si no se tiene presente.

⚠️ **Ningún patrón de ruta del service worker puede estar anclado con `^`.** El path que ve el navegador (y por lo tanto el service worker) es `/VanesaRodriguez/api/studies/<id>/file`, **no** `/api/studies/...`: el stripeo del prefijo lo hace el Nginx del host, mucho después de que el SW ya decidió qué hacer con el request.

**Incidente 23/08 — descargar un documento dejaba la pestaña en blanco.** La config tenía `navigateFallbackDenylist: [/^\/api\//, /^\/health/]`. Ese `^` hacía que la denylist nunca matcheara, así que al abrir un documento (que es una navegación) el service worker respondía `index.html` en vez del archivo.

El síntoma despistaba: la consola mostraba 404 en `index-*.js` / `index-*.css` y 401 en `manifest.webmanifest`, porque ese `index.html` resolvía sus assets relativos a `/VanesaRodriguez/api/studies/<id>/`. Parecía caché del navegador o assets faltantes — no era ninguna de las dos: los archivos estaban perfectos en el contenedor. Se descartó caché confirmando que fallaba igual en ventana privada.

Correcto: `navigateFallbackDenylist: [/\/api\//, /\/health/]` (sin ancla), mismo criterio que los predicados `url.pathname.includes('/api/')`.

Por lo mismo, todo path de asset en HTML/manifest tiene que ser **relativo** (`./icon-64.png`, nunca `/icon-64.png`) y `base: './'` en `vite.config.js` no se toca.

**Contra la "versión vieja pegada":** el Nginx del client sirve `sw.js`, `workbox-*.js`, `manifest.webmanifest` e `index.html` con `Cache-Control: no-cache`, y `/assets/` con `immutable` (seguro porque llevan hash en el nombre). Eso más `registerType: 'autoUpdate'` + `skipWaiting`/`clientsClaim` hace que un deploy nuevo se tome solo, sin pedirle nada al cliente.

**Builds reproducibles:** `client/` tiene su propio `package-lock.json` y el Dockerfile usa `npm ci` (no `npm install`). El build context de Docker es solo `client/`, así que **no ve** el lockfile del workspace raíz: sin lockfile propio, cada rebuild podía resolver versiones levemente distintas y generar hashes de archivo nuevos **sin que cambiara una línea de código**, dejando `index.html` apuntando a assets inexistentes. Eso también se diagnostica mal como "caché del navegador".

## 11. Clientes activos

| Slug | Puerto client | URL | DB |
|---|---|---|---|
| VanesaRodriguez | 3010 | `https://kinetic.frodosoft.com.ar/VanesaRodriguez/` | `/srv/storage/kinetic/VanesaRodriguez/database/kinetic.db` |
| Prueba | 3011 | `https://kinetic.frodosoft.com.ar/Prueba/` | `/srv/storage/kinetic/Prueba/database/kinetic.db` |

Próximos clientes: puerto 3012 en adelante.

## 12. Agregar un nuevo cliente

```bash
# 1. Copiar template
cp -r /srv/docker/kinetic/clientes/_template /srv/docker/kinetic/clientes/NuevoCliente

# 2. Editar docker-compose.yml: cambiar SLUG por NuevoCliente y PORT por 3011
# 3. Crear y editar .env con los datos del nuevo cliente

# 4. Crear storage
mkdir -p /srv/storage/kinetic/NuevoCliente/{database,uploads}

# 5. Levantar
cd /srv/docker/kinetic/clientes/NuevoCliente
docker compose up -d --build

# 6. Verificar
curl http://127.0.0.1:3011/health

# 7. Agregar location en Nginx y recargar
#    (ver sección 10 para el bloque nginx)
nginx -t && systemctl reload nginx
```

## 13. Desarrollo local

```bash
cd /srv/docker/kinetic
npm run dev
```

Levanta el server Express en el puerto 4000 y el cliente Vite en el 5173. Vite proxea `/api` a `http://localhost:4000`. No se necesita Docker ni APP_BASE_PATH en desarrollo.

## 14. Actualización de la aplicación (pull + rebuild)

```bash
cd /srv/docker/kinetic
git branch --show-current      # ← VERIFICAR PRIMERO (ver nota abajo)
git fetch origin
git merge --ff-only origin/main

# Rebuild y restart, por cliente
cd clientes/VanesaRodriguez
docker compose build client server
docker compose up -d

cd /srv/docker/kinetic/clientes/Prueba
docker compose build client server
docker compose up -d
```

El `git pull` se hace **una sola vez** desde la raíz `/srv/docker/kinetic`: todos los clientes comparten el mismo checkout, no hay que repetirlo por carpeta.

⚠️ **Verificar en qué rama está parado el checkout del VPS.** El 22/08 se perdió un buen rato diagnosticando "la PWA no instala": el VPS estaba en una rama vieja (`claude/proyecto-vps-e5sshs`), así que `git pull` respondía *"Already up to date"* y el build salía sin los cambios, aunque estuvieran mergeados en `main`. Si `git branch --show-current` no dice `main`, hacer `git merge --ff-only origin/main`.

⚠️ Cuando el cambio toca **dependencias o el Dockerfile**, agregar `--no-cache` a ese servicio para que Docker no reutilice una capa vieja:

```bash
docker compose build --no-cache client
```

**Contenedores huérfanos de un proyecto Compose anterior:** si `docker compose up -d` falla con *"container name is already in use"*, son restos de cuando el compose no tenía `name:` explícito (el proyecto se llamaba `vanesarodriguez` en vez de `kinetic-vanesarodriguez`, así que Compose los ve como de otro stack). Todos los volúmenes son bind mounts, así que borrar los contenedores **no toca los datos**:

```bash
docker inspect kinetic_vr_server --format '{{json .Mounts}}'   # confirmar que son bind
docker rm -f kinetic_vr_server kinetic_vr_client kinetic_prueba_server kinetic_prueba_client
# y volver a levantar cada cliente con docker compose up -d
```

## 15. Migración desde PM2 (histórico)

Antes del 16/08/2026, Kinetic corría bare metal con PM2:

- Un proceso PM2 por cliente (`kinetic-VanesaRodriguez` en puerto 9001)
- Express servía tanto la API como el build estático de React
- `ecosystem.config.cjs` leía `clients.json` para generar los procesos
- `APP_BASE_PATH=/kinetic/<slug>` hacía que Express montara el router en ese prefijo

En la migración a Docker:
- Se eliminó el static serving de Express (`app.js`) — el client Nginx lo hace
- Se eliminó `APP_BASE_PATH` — Nginx stripea el prefijo antes de llegar al contenedor
- `prisma generate` se movió al `Dockerfile` (build time), no runtime
- `clients.json` y `ecosystem.config.cjs` quedaron en el repo pero sin uso

## 16. Comandos de diagnóstico

```bash
# Estado de contenedores de un cliente
cd /srv/docker/kinetic/clientes/VanesaRodriguez
docker compose ps
docker compose logs --tail=200 server
docker compose logs --tail=100 client

# Test de health antes de tocar Nginx
curl http://127.0.0.1:3010/health

# Test de API
curl http://127.0.0.1:3010/api/meta

# Inspeccionar mounts
docker inspect kinetic_vr_server --format '{{range .Mounts}}{{println .Type "|" .Source "->" .Destination}}{{end}}'

# Estado de la SQLite
sqlite3 /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db ".tables"
sqlite3 /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db "PRAGMA integrity_check;"

# Nginx
nginx -t
systemctl reload nginx
```

## 17. Advertencias críticas

- ❌ No ejecutar `docker compose down -v` — aunque Kinetic usa bind mounts (no volúmenes nombrados), siempre verificar antes.
- ❌ No commitear `clientes/*/.env` ni `google-credentials.json` / `google-token.json` — están en `.gitignore`.
- ❌ No cambiar el `proxy_pass` de Nginx a un cliente hasta verificar con `curl` que el contenedor responde.
- ⚠️ El **trailing slash** en `proxy_pass` es crítico. Sin él, el path no se stripea y la app rompe.
- ⚠️ El port del client container (3010, 3011…) debe ser único por cliente en el host.
- ⚠️ Configurar backups de `/srv/storage/kinetic/` — contiene datos de pacientes **y, desde el 23/08, también la tabla `User`**: sin backup, perder la DB significa además que nadie puede loguearse. **Sigue pendiente.**
- ⚠️ `JWT_SECRET` distinto por cliente y estable en el tiempo: si se cambia, se invalidan todas las sesiones de ese consultorio.
- ⚠️ Nunca anclar con `^` un patrón de ruta del service worker (sección 10b) — la app vive bajo un subpath.
- ⚠️ Antes de culpar a la caché del navegador por una "versión vieja", comparar los hashes reales: si coinciden, el problema **no** es caché.
  ```bash
  docker exec kinetic_<slug>_client ls /usr/share/nginx/html/assets/
  curl -s https://kinetic.frodosoft.com.ar/<slug>/ | grep -o 'assets/index[^"]*'
  curl -sI https://kinetic.frodosoft.com.ar/<slug>/   # cf-cache-status debe ser DYNAMIC
  ```

## 18. Mapa rápido

```
APP:              /srv/docker/kinetic
CLIENTES:         /srv/docker/kinetic/clientes/<slug>/docker-compose.yml
STORAGE:          /srv/storage/kinetic/<slug>/database/kinetic.db
                  /srv/storage/kinetic/<slug>/uploads/
CONTENEDORES:     kinetic_<slug>_server (red interna)
                  kinetic_<slug>_client (127.0.0.1:<port>:80)
NGINX:            /etc/nginx/sites-enabled/facturacion-web (puerto 80)
GIT:              JP-Rev/Kinetic
```
