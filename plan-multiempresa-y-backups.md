# Plan: multiempresa real por proyecto, storage y backups

Punto de partida al 17 de agosto de 2026: ya hay dominio (`frodosoft.com.ar`) funcionando (usado en `proyectos/kinetic.md`). Este documento junta, en un solo lugar, la revisión pendiente de los tres proyectos alojados en el VPS, el reordenamiento de `/srv/storage` y el plan de backups. Es un documento de trabajo — se va a ir marcando qué está hecho y qué falta.

## 1. Estado por proyecto

| Proyecto | Multiempresa hoy | Modelo de DB | Objetivo |
|---|---|---|---|
| **Kinetic** | ✅ Sí, real | Una SQLite **por cliente**, un stack Docker completo por cliente (`kinetic_<slug>_server` + `kinetic_<slug>_client`) | Es el modelo de referencia — ver `proyectos/kinetic.md` |
| **Facturacion-Web** | ⚠️ Parcial | Todos los emisores (`Emitter`) viven en **una sola SQLite compartida** (`facturacion-web_sqlite_data`) | Pasar a una DB por empresa, igual que Kinetic |
| **Vet-Admin** | ❌ No, instancia única | Una sola SQLite (`vetadmin.db`), un solo stack Docker (`vetadmin_server`/`vetadmin_client`) | Multiempresa con DB por cliente, modelo Kinetic |

**Convención de dominio decidida (17/08):** un subdominio por app en Cloudflare, proxied (HTTPS lo maneja Cloudflare, modo Flexible) — `kinetic.frodosoft.com.ar` (ya activo), `frodosoft.frodosoft.com.ar` (Facturacion-Web, pendiente), `vetadmin.frodosoft.com.ar` (Vet-Admin, pendiente) — y dentro de cada subdominio, una ruta `/<slug>` por cliente.

## 2. Facturacion-Web → split de base de datos

Hoy: una sola base (`/var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db`) con todos los `Emitter` mezclados — ver `proyectos/facturacion-web.md`. Pasar al modelo de Kinetic implica varias decisiones de arquitectura, no solo mover archivos:

### 2.1 Preguntas de diseño a resolver (bloquean el trabajo de código)

- **¿Un contenedor por empresa (como Kinetic) o un solo backend que abre distintos archivos SQLite según el slug de la URL?** Kinetic levanta un stack Docker completo por cliente; Facturacion-Web hoy es un único `facturacion_server` para todos. Cambiar al modelo Kinetic implica generar un `docker-compose.yml` por empresa (como `clientes/<slug>/` en Kinetic) y automatizar el alta de un nuevo cliente.
- **¿Cómo se migran los datos existentes?** Hay que particionar cada tabla (`Client`, `Invoice`, `InvoiceItem`, `InvoiceFile`, `Payment`, `PointOfSale`, `WsaaToken`, `Product`) por `emitterId`/`Emitter`, crear una SQLite nueva por empresa con el mismo schema (`prisma migrate deploy`) y volcar solo las filas de esa empresa. Requiere un script de migración con verificación (`PRAGMA integrity_check`) antes de dar de baja la base compartida.
- **Rutas y Nginx.** Pasar de `location /` + `location /api/` genéricos a un subdominio dedicado `frodosoft.frodosoft.com.ar` con `location /<slug>/` por empresa y trailing-slash stripping (mismo patrón que `nginx/kinetic-frodosoft.conf` y `proyectos/kinetic.md` sección 10). Ver `proyectos/facturacion-web-pendientes.md` sección 1.

### 2.2 Esto es trabajo de código, no solo de infra

El split de la base y el cambio de arquitectura del backend viven en el repo `JP-Rev/Facturacion-Web`, no en este repo de infraestructura. Este repo (`Infra-Notes-VPS-Hostinger`) documenta el resultado (como ya hace con Kinetic), pero el código (Prisma, rutas, Dockerfile) hay que tocarlo en el otro repo.

### 2.3 Checklist (nada ejecutado todavía)

- [ ] Decidir el modelo de contenedores (uno por empresa vs. multi-tenant en un solo backend).
- [ ] Listar los `Emitter` actuales en la base compartida (`sqlite3 ... "SELECT id, name FROM Emitter;"`).
- [ ] Escribir y probar el script de partición de datos por empresa.
- [ ] Adaptar Prisma/backend al nuevo modelo elegido.
- [ ] Nuevo esquema de Nginx: subdominio `frodosoft.frodosoft.com.ar` + `/<slug>/` por empresa, como Kinetic.
- [ ] Migrar storage de clientes (ver sección 3).
- [ ] Dar de baja la base compartida solo después de validar que las nuevas bases por empresa están completas y con backup.

## 3. Reordenamiento de `/srv/storage`

Estado actual: `/srv/storage/clientes/` (Facturacion-Web, un solo directorio con subcarpetas por CUIT/cliente) y `/srv/storage/kinetic/<slug>/` (ya con el naming correcto).

### 3.1 Cambios acordados

- `/srv/storage/clientes` → renombrar a **`/srv/storage/frodosoft`** (Facturacion-Web es la app, pero el storage pasa a nombrarse por la marca/paraguas `frodosoft`, en línea con el dominio y con cómo va a quedar organizado el resto).
- Crear **`/srv/storage/vet-admin/`** para los archivos de Vet-Admin, con la misma convención por cliente que Kinetic (`/srv/storage/vet-admin/<slug>/...`).

### 3.2 Pasos para el rename de `clientes` → `frodosoft` (con downtime mínimo)

```bash
cd /srv/docker/facturacion-web
docker compose stop server          # el server tiene el bind mount abierto

mv /srv/storage/clientes /srv/storage/frodosoft

# Editar .env / docker-compose.yml del server:
#   CLIENT_STORAGE_ROOT=/srv/storage/frodosoft
#   bind mount: /srv/storage/frodosoft -> /srv/storage/frodosoft (mismo nombre a ambos lados, revisar código si el path está hardcodeado en algún lado además de la env var)

docker compose up -d --build
curl -i http://127.0.0.1/api/clients   # confirmar que sigue viendo los archivos
```

⚠️ Antes de mover nada, confirmar si `CLIENT_STORAGE_ROOT` (o el path `/srv/storage/clientes`) está hardcodeado en algún lugar del código además de la variable de entorno — si es así, hay que tocar el repo `Facturacion-Web` también, no alcanza con la env var.

### 3.3 Estructura final esperada en `/srv/storage`

```
/srv/storage/
├── frodosoft/<cuit_o_slug>/{certificados,comprobantes}/     ← Facturacion-Web (ex "clientes")
├── kinetic/<slug>/{database,uploads}/                        ← ya existe, sin cambios
└── vet-admin/<slug>/...                                      ← a crear cuando arranque el proyecto
```

## 4. Nginx — auditoría (relevada el 17/08, sigue habiendo pendientes)

Estado real confirmado desde el VPS (`ss -tlnp`, `cat /etc/nginx/sites-enabled/*`): Nginx sí está instalado (`1.24.0`) y es lo único que escucha el puerto 80. Tres sitios activos:

| Sitio | Sirve |
|---|---|
| `facturacion-web` | `server_name _;` (catch-all) — Facturacion-Web (`/`, `/api/`) + Kinetic por path (`/kinetic/Prueba/`, `/kinetic/VanesaRodriguez/`) |
| `admin-tools` | Portainer (`:8443`), File Browser (`:8081`), CloudBeaver (`:8979`), todos con Basic Auth |
| `kinetic-frodosoft` | `server_name kinetic.frodosoft.com.ar;` — Kinetic por subdominio, confirmado funcionando (ver `../nginx/kinetic-frodosoft.conf`) |
| `vetadmin-frodosoft` | `server_name vetadmin.frodosoft.com.ar;` — Vet-Admin por subdominio, confirmado funcionando (ver `../nginx/vetadmin-frodosoft.conf`) |

Checklist actualizado:

- [x] Confirmar que Nginx es el único que escucha :80 — sí (antes se creía que faltaba instalar, era un falso negativo de `nginx -v 2>/dev/null`).
- [x] Portainer/File Browser/CloudBeaver: resuelto con puertos dedicados + Basic Auth (no túnel SSH) — falta HTTPS, ver `../vps/servidor-base.md` sección 5.
- [x] Subdominio `kinetic.frodosoft.com.ar` — activo y probado (`/Prueba/`, `/VanesaRodriguez/`).
- [x] Subdominio `vetadmin.frodosoft.com.ar` — activo y probado. Requirió cambiar el modo SSL/TLS de Cloudflare de "Full" a "Flexible" (con "Full" tira 522, porque el VPS no tiene nada escuchando HTTPS en :443).
- [x] `vetadmin_client`/`vetadmin_server` ya no están en `0.0.0.0` — `server` sin puerto publicado, `client` en `127.0.0.1:3008`.
- [x] UFW revisado — está **activo** (no inactivo como se creía), con `22/80/443/8443/8081/8979` permitidos; no bloqueaba nada de esto.
- [ ] Agregar subdominio `frodosoft.frodosoft.com.ar` (Facturacion-Web) — ver `proyectos/facturacion-web-pendientes.md` sección 1. Mismo checklist que Kinetic/Vet-Admin: DNS proxied en Cloudflare + `nginx/frodosoft-frodosoft.conf` en este repo.
- [ ] El archivo `/etc/nginx/sites-available/facturacion-web` sigue mezclando Facturacion-Web y Kinetic por path — cuando Facturacion-Web tenga su propio subdominio, evaluar sacar de ahí las rutas `/kinetic/...` legacy (dejarían de usarse si todo pasa a `kinetic.frodosoft.com.ar`).
- [ ] Proxyar en Cloudflare `frodosoft.com.ar` y `www.frodosoft.com.ar` (hoy "DNS only", exponen la IP real) — menor, no urgente.
- [ ] Confirmar que ningún otro contenedor quedó publicado en `0.0.0.0` por error (repasar `docker ps` completo periódicamente).

## 5. Vet-Admin

Relevado el 17/08 vía `docker ps` y `cat docker-compose.yml`:

- Corre en `/srv/docker/vet-admin/docker-compose.yml`, un solo stack (`vetadmin_server` + `vetadmin_client`), sin slug/multiempresa todavía.
- `server` publica `${SERVER_PORT:-4010}:4000` y `client` publica `${CLIENT_PORT:-3008}:80`, **ambos sin restricción de host** (bind a `0.0.0.0`, accesibles desde toda Internet) — Nginx no tiene ningún `location` para Vet-Admin todavía, así que hoy esa es la única vía de acceso.
- Confirmado: es solo de prueba, nadie depende de esas URLs directas todavía — se puede cortar el acceso directo apenas el proxy de Nginx esté andando, sin coordinar downtime.
- Decisión: subdominio `vetadmin.frodosoft.com.ar` (mismo esquema que Kinetic), no ruta bajo el dominio principal.

- [x] Confirmar cómo el frontend de `vetadmin_client` llama a la API — resuelto: el `client` tiene su propio Nginx interno (`server/client/nginx.conf`, imagen `nginx:1.30`) que ya proxea `location /api/` a `http://server:4000` por la red Docker interna `vetadmin_net`. El frontend usa rutas relativas `/api`, no pega directo al puerto publicado. Conclusión: `vetadmin_server` **no necesita ningún puerto publicado al host** — igual que `kinetic_<slug>_server`.
- [x] Escribir `nginx/vetadmin-frodosoft.conf` en este repo (mismo patrón que `nginx/kinetic-frodosoft.conf`) — hecho, apunta a `127.0.0.1:3008` (el `client`).

### Checklist

- [x] Agregar DNS `vetadmin.frodosoft.com.ar` en Cloudflare.
- [x] Editar `/srv/docker/vet-admin/docker-compose.yml`: `server` sin `ports`, `client` en `127.0.0.1:${CLIENT_PORT:-3008}:80`.
- [x] Desplegar `nginx/vetadmin-frodosoft.conf` en el VPS.
- [x] Confirmado: `vetadmin.frodosoft.com.ar` funciona por HTTPS (vía Cloudflare); documentado en `proyectos/vet-admin.md`.
- [ ] Confirmar explícitamente que `179.198.127.11:3008`/`:4010` ya no responden desde afuera (se infiere del cambio de binding, pero no se hizo la prueba directa desde un navegador externo).
- [ ] Llevar Vet-Admin al modelo multiempresa de Kinetic (DB y stack por cliente) — trabajo de código, no de infra.

## 6. Backups — plan a definir

Objetivo: backup de las bases de datos (una por empresa/cliente, en los tres proyectos) y de los documentos en `/srv/storage`, con copia fuera del VPS.

### 6.1 Qué hay que respaldar

| Proyecto | Bases | Documentos |
|---|---|---|
| Facturacion-Web | Una SQLite por empresa (post-split) en `/srv/storage/frodosoft/<slug>/` (ubicación a definir tras el split) | Certificados y comprobantes en `/srv/storage/frodosoft/<slug>/` |
| Kinetic | `/srv/storage/kinetic/<slug>/database/kinetic.db` | `/srv/storage/kinetic/<slug>/uploads/` |
| Vet-Admin | A definir | A definir |

### 6.2 Esqueleto de solución (a refinar)

- Script único en `/srv/scripts/backup.sh` que recorra `/srv/storage/*/*/`, haga `sqlite3 <db> ".backup"` + `PRAGMA integrity_check` de cada base, y empaquete cada `<slug>` (DB + documentos) en un `.tar.zst`.
- Cron diario (horario a definir) que corra ese script.
- Copia **fuera del VPS** — destino todavía sin definir (opciones a evaluar: otro VPS/servidor, storage S3-compatible, etc.).
- Rotación/retención de backups — sin definir todavía (cuántos días/copias mantener).

Esta sección se deja abierta: se completa cuando se resuelvan las preguntas pendientes (destino externo, retención) y cuando el split de Facturacion-Web defina la ubicación final de sus bases.

## 7. Documentos relacionados

- [`proyectos/kinetic.md`](proyectos/kinetic.md) — modelo de referencia multiempresa.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) — estado actual de Facturacion-Web.
- [`proyectos/facturacion-web-pendientes.md`](proyectos/facturacion-web-pendientes.md) — dominio/HTTPS (ya con dominio activo, falta confirmar HTTPS) y rutas por cliente.
- [`vps/servidor-base.md`](vps/servidor-base.md) — estructura general del VPS.
