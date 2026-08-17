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
  → Cloudflare (HTTPS, modo Flexible) → VPS puerto 80 (HTTP)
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

`APP_BASE_PATH` ya **no existe** — el stripeo de path lo hace Nginx, no Express.

## 9. Docker Compose por cliente

```
server:
  build context: /srv/docker/kinetic  (raíz del repo)
  dockerfile:    server/Dockerfile
  bind mount:    /srv/storage/kinetic/<slug> → /srv/storage/kinetic/<slug>
  red:           interna (sin puerto expuesto al host)

client:
  build context: /srv/docker/kinetic/client
  dockerfile:    client/Dockerfile
  puerto:        127.0.0.1:<PORT>:80
  red:           misma red interna que server
```

## 10. Nginx del host

Archivo: `/etc/nginx/sites-available/kinetic-frodosoft` (`server_name kinetic.frodosoft.com.ar;`, puerto 80 — HTTPS lo termina Cloudflare, modo Flexible). Copia versionada: [`../nginx/kinetic-frodosoft.conf`](../nginx/kinetic-frodosoft.conf).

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
git pull origin main

# Rebuild y restart de un cliente específico
cd clientes/VanesaRodriguez
docker compose up -d --build

# Para rebuild de todos los clientes
for dir in /srv/docker/kinetic/clientes/*/; do
  [ -f "$dir/docker-compose.yml" ] && docker compose -f "$dir/docker-compose.yml" up -d --build
done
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
- ⚠️ Configurar backups de `/srv/storage/kinetic/` — contiene datos de pacientes.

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
