# Plan: multiempresa real por proyecto, storage y backups

Punto de partida al 17 de agosto de 2026: ya hay dominio (`frodosoft.com.ar`) funcionando (usado en `proyectos/kinetic.md`). Este documento junta, en un solo lugar, la revisión pendiente de los tres proyectos alojados en el VPS, el reordenamiento de `/srv/storage` y el plan de backups. Es un documento de trabajo — se va a ir marcando qué está hecho y qué falta.

## 0. 🔴 Crítico: Facturacion-Web no tiene autenticación real en el backend

Descubierto el 17/08 al revisar `server/src/app.js` del repo `JP-Rev/Facturacion-Web`: **ninguna ruta `/api/*` valida sesión ni token**. El login del frontend (`App.jsx`) es cosmético — compara usuario/contraseña contra un array en `localStorage` del navegador, pero nunca se lo manda al backend. Cualquiera con la URL puede leer/editar/borrar clientes, facturas, productos y emisores, emitir facturas reales contra ARCA, y `GET /api/emitters` devuelve `keyPassword`/`smtpPassword` en texto plano (el `.pem` de la clave privada en sí no parece servible por HTTP, pero la contraseña que lo protege sí queda expuesta).

Esto ya era así antes, pero el subdominio HTTPS que armamos hoy (`app.frodosoft.com.ar`) lo hace más fácil de encontrar.

**Mitigación aplicada (17/08):** Basic Auth en Nginx sobre los dos sitios que sirven Facturacion-Web (`app-frodosoft.conf` y `facturacion-web-catchall.conf`), reutilizando el mismo `.htpasswd_admin_tools` de las herramientas admin. Es un parche, no la solución final.

**Fix real implementado y desplegado (17/08, mismo día):** JWT en cookie httpOnly, `requireAuth` en todas las rutas `/api/*`, `GET/POST/PUT /api/emitters` ya no exponen `keyPassword`/`smtpPassword`. Detalle completo en `CLAUDE.md` del repo `Facturacion-Web`, sección "Autenticacion real". Probado localmente de punta a punta (backend real + SQLite temporal) y desplegado en producción. **El `auth_basic` de Nginx ya se sacó** (`nginx/app-frodosoft.conf` y `nginx/facturacion-web-catchall.conf`) — el login real de la app es ahora la única barrera.

Esto se conecta directo con la sección 2 (split multiempresa): la elección de modelo (contenedor por empresa vs. shared-DB) también afecta qué tan grave es un futuro bug de autorización — con contenedor por empresa, un fallo de auth solo expone los datos de esa empresa, no los de todas.

## 0b. 🔴 Incidente: Compose confundió proyectos por nombre de carpeta repetido

Durante el cutover de Facturacion-Web al modelo Kinetic (17/08), `docker compose up -d --build` corrido desde `/srv/docker/facturacion-web/clientes/VanesaRodriguez/` **recreó/destruyó** `kinetic_vr_server` y `kinetic_vr_client` (los contenedores reales de Kinetic para esa misma empresa) en vez de crear los de Facturacion-Web.

**Causa:** Docker Compose deriva el nombre de proyecto del nombre de la carpeta actual si no se especifica explícitamente. `VanesaRodriguez` es el nombre de carpeta de cliente tanto en `kinetic/clientes/VanesaRodriguez/` como en `facturacion-web/clientes/VanesaRodriguez/` — mismo nombre de proyecto derivado ("vanesarodriguez") en las dos apps. Compose vio los contenedores de Kinetic como si fueran el estado previo del propio stack de Facturacion-Web y los reemplazó.

**Recuperación:** sin pérdida de datos — los bind mounts (`/srv/storage/kinetic/VanesaRodriguez/`) quedaron intactos, solo hubo que volver a `docker compose up -d --build` desde la carpeta de Kinetic para recrear los contenedores.

**Fix aplicado (mismo día, en ambos repos):** se agregó `name:` explícito a **todos** los `docker-compose.yml` de `clientes/<slug>/` en `Facturacion-Web` y en `Kinetic` (los ya existentes y los `_template/`), con un nombre de proyecto único por app+slug (ej. `facturacion-web-vanesarodriguez`, `kinetic-vanesarodriguez`). Esto es obligatorio para **cualquier** app que use este patrón de `clientes/<slug>/` — incluida Vet-Admin cuando pase a multiempresa (ver sección 5): agregar `name:` desde el primer cliente, no esperar a que choque.

## 1. Estado por proyecto

| Proyecto | Multiempresa hoy | Modelo de DB | Objetivo |
|---|---|---|---|
| **Kinetic** | ✅ Sí, real | Una SQLite **por cliente**, un stack Docker completo por cliente (`kinetic_<slug>_server` + `kinetic_<slug>_client`) | Es el modelo de referencia — ver `proyectos/kinetic.md` |
| **Facturacion-Web** | ⚠️ Parcial | Todos los emisores (`Emitter`) viven en **una sola SQLite compartida** (`facturacion-web_sqlite_data`) | Pasar a una DB por empresa, igual que Kinetic |
| **Vet-Admin** | ❌ No, instancia única | Una sola SQLite (`vetadmin.db`), un solo stack Docker (`vetadmin_server`/`vetadmin_client`) | Multiempresa con DB por cliente, modelo Kinetic |

**Convención de dominio decidida (17/08):** un subdominio por app en Cloudflare, proxied (HTTPS lo termina Cloudflare; el modo era Flexible cuando se decidió esto y pasó a **Full (strict)** el 31/08, ver [`vps/seguridad.md`](vps/seguridad.md) sección 1) — `kinetic.frodosoft.com.ar` (ya activo), `app.frodosoft.com.ar` (Facturacion-Web, pendiente), `vetadmin.frodosoft.com.ar` (Vet-Admin, pendiente) — y dentro de cada subdominio, una ruta `/<slug>` por cliente.

## 2. Facturacion-Web → split de base de datos

Hoy: una sola base (`/var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db`) con todos los `Emitter` mezclados — ver `proyectos/facturacion-web.md`. **Decisión tomada (17/08): modelo Kinetic, un contenedor por empresa.** Con hasta ~10 empresas esperadas, el overhead de RAM de un stack Docker por cliente no es un problema real, y a cambio se gana aislamiento físico de verdad (no solo un `WHERE emitterId = ...` en cada query) — cada empresa corre su propio proceso, su propia DB, sin forma de que un bug cruce datos entre clientes.

### 2.1 Arquitectura decidida

- **Un `docker-compose.yml` por empresa**, igual estructura que `clientes/<slug>/` en Kinetic: `server` (Node/Express/Prisma) sin puerto publicado al host (solo red interna), `client` (Nginx + build de React) en `127.0.0.1:<puerto>`.
- **SQLite por bind mount, no volumen Docker nombrado** (cambio respecto al esquema actual). Kinetic usa bind mount porque es más simple de backupear (es un archivo cualquiera en el filesystem del host, no hay que pasar por `docker volume`/`_data`) y de inspeccionar. Cada empresa: `/srv/storage/frodosoft/<slug>/database/facturacion.db`.
- **Rango de puertos para los `client` de Facturacion-Web:** `3020`, `3021`, `3022`... (Kinetic ya usa 3010/3011, Vet-Admin usa 3008 — se elige un rango separado para no pisarse).
- **Nginx:** subdominio `app.frodosoft.com.ar` (ya armado, ver `proyectos/facturacion-web-pendientes.md`), con `location /<slug>/` por empresa y trailing-slash stripping — mismo patrón exacto que `nginx/kinetic-frodosoft.conf` y `proyectos/kinetic.md` sección 10.
- **Slug:** cada `Emitter` necesita un slug único y estable (ej. `vanesarodriguez`). Puede coincidir en texto con un slug de Kinetic (son namespaces separados, `app.frodosoft.com.ar/vanesarodriguez/` no choca con `kinetic.frodosoft.com.ar/VanesaRodriguez/`), pero es una decisión de código: agregar el campo a `Emitter` si no existe.

### 2.2 Estructura de carpetas resultante (espejo de Kinetic)

```
/srv/docker/facturacion-web/
├── server/                          ← código fuente compartido (Dockerfile, Prisma schema)
├── client/                          ← código fuente compartido (Dockerfile, src React)
├── clientes/
│   ├── _template/
│   │   └── docker-compose.yml       ← copiar para cada empresa nueva
│   └── <slug>/
│       ├── docker-compose.yml
│       └── .env                     ← gitignoreado

/srv/storage/frodosoft/<slug>/
├── database/facturacion.db          ← SQLite propia de esa empresa
├── certificados/                    ← cert.crt, privada.pem, pedido.csr
└── comprobantes/                    ← XML/JSON de facturas emitidas
```

### 2.3 Migración de datos (boceto de script — a probar y refinar antes de correr en real)

Por cada `Emitter` de la base compartida:

1. **Listar emisores:** `sqlite3 facturacion.db "SELECT id, name FROM Emitter;"` → asignar un slug a cada uno (decisión manual, no automática).
2. **Crear la DB nueva con el schema correcto:** correr `npx prisma migrate deploy` (del repo `Facturacion-Web`) apuntando `DATABASE_URL` al archivo nuevo y vacío — esto crea todas las tablas sin datos.
3. **Copiar solo las filas de esa empresa**, usando `ATTACH DATABASE` de SQLite para copiar entre los dos archivos en una sola sesión, respetando el orden de FKs:

   ```sql
   ATTACH DATABASE '/ruta/compartida/facturacion.db' AS old;
   ATTACH DATABASE '/srv/storage/frodosoft/<slug>/database/facturacion.db' AS new;

   INSERT INTO new.Emitter     SELECT * FROM old.Emitter     WHERE id = '<emitterId>';
   INSERT INTO new.PointOfSale SELECT * FROM old.PointOfSale WHERE emitterId = '<emitterId>';
   INSERT INTO new.Client      SELECT * FROM old.Client      WHERE emitterId = '<emitterId>';
   INSERT INTO new.Product     SELECT * FROM old.Product     WHERE emitterId = '<emitterId>';
   INSERT INTO new.Invoice     SELECT * FROM old.Invoice     WHERE emitterId = '<emitterId>';
   INSERT INTO new.InvoiceItem SELECT * FROM old.InvoiceItem WHERE invoiceId IN (SELECT id FROM new.Invoice);
   INSERT INTO new.InvoiceFile SELECT * FROM old.InvoiceFile WHERE invoiceId IN (SELECT id FROM new.Invoice);
   INSERT INTO new.Payment     SELECT * FROM old.Payment     WHERE invoiceId IN (SELECT id FROM new.Invoice);
   INSERT INTO new.WsaaToken   SELECT * FROM old.WsaaToken   WHERE emitterId = '<emitterId>';
   INSERT INTO new.User        SELECT * FROM old.User        WHERE companyId = '<emitterId>';
   ```

   (Nombres de columnas/FKs a confirmar contra el `schema.prisma` real antes de correrlo — esto es un boceto basado en las tablas conocidas por `proyectos/facturacion-web.md`.)

4. **Verificar:** `PRAGMA integrity_check;` en la base nueva, y comparar counts (`SELECT COUNT(*) FROM Invoice` en vieja filtrada vs. nueva) antes de dar por buena la migración de esa empresa.
5. **Mover el storage** de esa empresa (`certificados/`, `comprobantes/`) de `/srv/storage/frodosoft/<carpeta_vieja>/` a `/srv/storage/frodosoft/<slug>/` (ver sección 3 para el rename general de `clientes` → `frodosoft`).
6. **No borrar la base compartida** hasta validar TODAS las empresas migradas y tener backup — queda como fallback de lectura.

### 2.4 Esto es trabajo de código, no solo de infra — actualizado 17/08, ya implementado

Se agregó el repo `JP-Rev/Facturacion-Web` a una sesión de Claude y se implementó el split (rama `claude/facturacion-web-repo-connection-xzikh7`, pusheada). Resultado, confirmado contra el código real de Kinetic antes de escribirlo (no es una suposición):

- **No hizo falta "resolución de la DB propia por proceso" como código nuevo.** No hay routing dinámico ni un Prisma Client por tenant dentro de un mismo proceso — cada empresa es simplemente un `docker-compose` distinto con su propio `DATABASE_URL` fijo por variable de entorno, exactamente como ya hace Kinetic. El único código nuevo real fue `client/vite.config.js` → `base: './'` (paths de assets relativos, necesario para servir bajo `/<slug>/`).
- **No hizo falta agregar `slug` a `Emitter` en el schema de Prisma.** El slug es puramente un concepto de deploy/URL (nombre de la carpeta en `clientes/<slug>/`, nombre del contenedor, el `location` de Nginx) — la app dentro de cada contenedor nunca necesita saber "cuál es mi slug" porque solo ve su propia empresa. Si en el futuro se arma un panel de administración central que liste empresas, ahí sí podría hacer falta, pero no para que el split funcione.
- **`server/src/clientStorage.js` no se tocó.** `resolveClientStorageDir()` ya resolvía dinámicamente por prefijo de CUIT dentro de `CLIENT_STORAGE_ROOT`; al montar en el bind mount de cada contenedor solo la carpeta de esa empresa, la resolución queda aislada sola.
- **El script de partición de datos (sección 2.3) no hizo falta correrlo.** Sigue habiendo una sola empresa real (Vanesa) y su base ya vivía sola en su propio archivo desde el 17/08 (bind mount, ver sección 4 de este documento) — no hay datos de otra empresa mezclados que separar. El boceto de la sección 2.3 queda documentado por si alguna vez hace falta importar datos de un tercero a este modelo, pero no fue necesario para este split.

### 2.5 Checklist

- [x] Decidir el modelo de contenedores — **uno por empresa, modelo Kinetic** (17/08, volumen esperado ~10 empresas).
- [x] Decidir SQLite por bind mount (no volumen Docker nombrado) y rango de puertos (`3020+`).
- [x] ~~Listar los `Emitter` actuales... asignarles slug~~ — no aplica, sigue habiendo una sola empresa real (Vanesa) y no hace falta el campo en la DB (ver 2.4).
- [x] ~~Agregar campo `slug` único a `Emitter`~~ — no aplica, ver 2.4.
- [x] ~~Escribir y probar el script de partición de datos~~ — no aplica todavía, no hay datos mezclados que separar (ver 2.4).
- [x] Adaptar Dockerfile/compose del repo `Facturacion-Web` al modelo por cliente — hecho: `clientes/_template/` (parametrizado) + `clientes/VanesaRodriguez/` (mismos nombres/puertos que el compose viejo, para cutover de bajo riesgo). `docker-compose.yml` de raíz eliminado.
- [x] Nuevo esquema de Nginx: `location /<slug>/` por empresa en `nginx/app-frodosoft.conf`, como Kinetic — activado el 19/08 con el alta de GreenBox (segunda empresa real), ver sección 2.8 más abajo. Vanesa pasa de servirse en la raíz a `/VanesaRodriguez/`.
- [x] Migrar storage de clientes — ya hecho el 17/08 (ver sección 3), antes de este split de código.
- [ ] Ejecutar el cutover real en el VPS (server viejo → `clientes/VanesaRodriguez/`) — ver runbook nuevo en sección 2.6. **No ejecutado todavía.**
- [ ] Dar de baja la base compartida (volumen `facturacion-web_sqlite_data`) solo después de validar el cutover y tener backup — sigue de respaldo, no tocar.

### 2.6 Runbook: cutover de Vanesa en el VPS

Bajo riesgo: nombres de contenedor, puertos y el path de la SQLite quedan **idénticos** a los actuales (el bind mount del 17/08 no se mueve) — Nginx no debería necesitar ningún cambio.

```bash
cd /srv/docker/facturacion-web

# 1. Parar el stack viejo (sin -v: no tocar volumenes ni bind mounts)
docker compose ps
docker compose down

# 2. Traer el codigo nuevo
git pull origin main
# el docker-compose.yml de raiz ya no existe en el repo -- normal, se reemplaza por clientes/VanesaRodriguez/

# 3. Crear el .env de la empresa (no viene en el repo, es igual a como era server/.env)
cp clientes/_template/.env.example clientes/VanesaRodriguez/.env
# completar clientes/VanesaRodriguez/.env con el JWT_SECRET actual (no generar uno nuevo,
# invalidaria sesiones existentes) y ARCA_ENV=prod

# 4. Levantar el stack nuevo
cd clientes/VanesaRodriguez
docker compose up -d --build

# 5. Verificar que quedo igual que antes
docker compose ps
docker compose logs --tail=100 server
curl -I http://127.0.0.1:4000
curl -I http://127.0.0.1:3007
curl -I https://app.frodosoft.com.ar
curl -i https://app.frodosoft.com.ar/api/clients
```

Si algo falla: el volumen viejo `facturacion-web_sqlite_data` sigue existiendo de respaldo (congelado desde el 17/08) y `/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/` no se tocó en este cutover — solo cambia desde qué carpeta se levanta el contenedor. Después de confirmar que anda, el flujo de actualización pasa a ser `cd clientes/VanesaRodriguez && docker compose up -d --build` tras cada `git pull` (ver `CLAUDE.md` de `Facturacion-Web`), y el `git stash` de `docker-compose.yml` que documentaba `facturacion-web.md` sección 10 deja de hacer falta para este proyecto (ya no queda ningún volumen `external: true` que preservar).

### 2.7 Runbook: agregar una empresa nueva

Calcado del de Kinetic (`kinetic.md` sección 12), usando `clientes/_template/` del repo `Facturacion-Web`:

```bash
cd /srv/docker/facturacion-web
cp -r clientes/_template clientes/NuevaEmpresa

# Editar clientes/NuevaEmpresa/docker-compose.yml:
#   - name: facturacion-web-SLUG -> nombre real (OBLIGATORIO, ver seccion 0b -- sin
#     esto Compose puede confundir el proyecto con el de otra app que use el mismo
#     nombre de carpeta de cliente, y recrear/borrar sus contenedores)
#   - container_name: facturacion_SLUG_server / facturacion_SLUG_client -> nombre real
#   - CUIT_SLUG en DATABASE_URL y en el bind mount -> ej. 20111222333_NuevaEmpresa
#   - PORT del client -> siguiente puerto libre en el rango 3020+

cp clientes/_template/.env.example clientes/NuevaEmpresa/.env
# completar JWT_SECRET propio, ARCA_ENV

mkdir -p /srv/storage/frodosoft/<CUIT>_NuevaEmpresa/{certificados,comprobantes,database}
# subir certificado ARCA y clave privada a certificados/ antes de emitir el primer comprobante

cd clientes/NuevaEmpresa
docker compose up -d --build
docker compose ps
docker compose logs --tail=100 server
curl http://127.0.0.1:<PORT>/    # responde el client (el server no publica puerto, por diseno)
```

Agregar en Nginx (`app-frodosoft.conf`, `server_name app.frodosoft.com.ar`):

```nginx
location /NuevaEmpresa/ {
    proxy_pass http://127.0.0.1:<PORT>/;   # trailing slash -- stripea el prefijo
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

```bash
nginx -t && systemctl reload nginx
```

### 2.8 Activación del split por path en `app.frodosoft.com.ar` (19/08, alta de GreenBox)

Con GreenBox (CUIT 20305716619) como segunda empresa real, se activó el esquema `location /<slug>/` que hasta ahora quedaba pendiente (Vanesa era la única empresa y se servía en la raíz). Cambios:

- **`nginx/app-frodosoft.conf` reescrito**: ya no tiene `location /` sirviendo Vanesa en la raíz. Ahora `location /VanesaRodriguez/ -> 127.0.0.1:3007` y `location /GreenBox/ -> 127.0.0.1:3020`, mismo patrón trailing-slash que `kinetic-frodosoft.conf`. Se agregaron redirects 301 de `/VanesaRodriguez` y `/GreenBox` (sin barra final) a la versión con barra, porque las rutas relativas del frontend (ver punto siguiente) dependen de que el navegador resuelva contra el directorio correcto.
- **Bug real encontrado y corregido en el repo `Facturacion-Web` (commit del 19/08) antes de poder activar este split**: el frontend (`client/src/App.jsx`) armaba todas las llamadas a la API como `${API_BASE}/api/...` — con barra inicial, es decir **absolutas contra la raíz del dominio**, sin importar bajo qué path estuviera cargada la SPA. Con el split por `/<slug>/` esto rompía todo: una pestaña abierta en `https://app.frodosoft.com.ar/VanesaRodriguez/` seguía pegándole a `https://app.frodosoft.com.ar/api/...` (ignorando el prefijo), y como ya no hay ningún `location /api/` a nivel raíz (se sacó el 17/08, todo el tráfico de API va por el `client` de cada empresa), esas llamadas tiraban 404. Fix: se sacó la barra inicial (`${API_BASE}api/...`), volviendo la ruta relativa al documento actual — el navegador la resuelve contra `/VanesaRodriguez/` o `/GreenBox/` según corresponda. **Este fix es un prerequisito duro para desplegar el nuevo `app-frodosoft.conf`** — si se activa el Nginx nuevo sin haber desplegado antes el código con el fix, la app queda inutilizable (carga la pantalla de login pero ninguna request a la API funciona) hasta que se haga `docker compose up -d --build` en cada empresa.
- **Verificado en este entorno** (sin acceso al VPS): harness local con Express simulando el trailing-slash stripping de Nginx + Playwright cargando la SPA real desde `/VanesaRodriguez/` — confirmado que las llamadas a la API salen como `/VanesaRodriguez/api/...` y nunca como `/api/...` a secas.
- **Orden de deploy recomendado** (evitar la ventana de rotura): primero `git pull && docker compose up -d --build` en **cada** empresa (Vanesa y GreenBox) para que el código con el fix esté corriendo, y recién después reemplazar `app-frodosoft.conf` en Nginx y hacer `nginx -t && systemctl reload nginx`. Si se hace al revés (Nginx primero), hay una ventana donde `app.frodosoft.com.ar/VanesaRodriguez/` carga pero ninguna acción funciona, hasta terminar el redeploy del código.
- El sitio catch-all (`facturacion-web-catchall.conf`, acceso legacy por IP/sin Host header) **no se tocó** — sigue sirviendo a Vanesa en la raíz vía `127.0.0.1:3007`, sin split. Es un acceso secundario (no la vía principal, que es el subdominio), se puede migrar después si hace falta.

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
- [x] Subdominio `vetadmin.frodosoft.com.ar` — activo y probado. Requirió cambiar el modo SSL/TLS de Cloudflare de "Full" a "Flexible" (con "Full" tiraba 522, porque el VPS no tenía nada escuchando HTTPS en :443). **Superado el 31/08**: Nginx ya escucha en :443 con certificado Origin y Cloudflare volvió a Full (strict) — no volver a Flexible.
- [x] `vetadmin_client`/`vetadmin_server` ya no están en `0.0.0.0` — `server` sin puerto publicado, `client` en `127.0.0.1:3008`.
- [x] UFW revisado — está **activo** (no inactivo como se creía), con `22/80/443/8443/8081/8979` permitidos; no bloqueaba nada de esto.
- [x] Subdominio `app.frodosoft.com.ar` (Facturacion-Web) — activo y probado (17/08). Pasó de servir a Vanesa en la raíz a split por path (`/VanesaRodriguez/`, `/GreenBox/`) el 19/08 con el alta de GreenBox — ver sección 2.8. **Pendiente de confirmar en el VPS real** (esta sesión no tiene acceso): que ambos paths respondan y que las llamadas a la API salgan relativas al prefijo correcto, no a la raíz.
- [x] SQLite de Facturacion-Web pasada de volumen Docker nombrado a bind mount (`/srv/storage/frodosoft/27345468272_Vanesa_Rodriguez/database/facturacion.db`) — paso previo al split, ver sección 2.
- [x] Storage `clientes` → `frodosoft` renombrado (17/08) — ver sección 3, aunque falta terminar de aplicar el resto de esa sección (Vet-Admin todavía no tiene su carpeta de storage).
- [x] CloudBeaver de Facturacion-Web re-apuntado al bind mount nuevo (dejó de mirar el volumen viejo congelado).
- [x] Las rutas legacy `/kinetic/Prueba/` y `/kinetic/VanesaRodriguez/` se sacaron del sitio `facturacion-web` (17/08) — ese sitio ya solo sirve Facturacion-Web, sin mezclar proyectos.
- [x] Proxyar en Cloudflare `frodosoft.com.ar` y `www.frodosoft.com.ar` — hecho el 21/10 con la landing. La IP igual queda publicada por `mx.frodosoft.com.ar` (correo, no se puede proxear): ver `vps/seguridad.md` sección 4.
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
- [ ] Llevar Vet-Admin al modelo multiempresa de Kinetic (DB y stack por cliente) — trabajo de código, no de infra. **Importante:** cuando se arme `clientes/_template/` para Vet-Admin, agregar `name:` explícito desde el primer cliente (ver incidente en sección 0b — un nombre de carpeta de cliente repetido entre apps puede hacer que Compose recree/borre contenedores de otra app).

## 6. Backups

**Resuelto (28/08) — ver [`vps/backups.md`](vps/backups.md), que es el documento canónico.** Esta sección queda solo como resumen y como registro de las decisiones tomadas.

### 6.1 Qué hay que respaldar

| Proyecto | Bases | Documentos |
|---|---|---|
| Facturacion-Web | `/srv/storage/frodosoft/<CUIT>_<Nombre>/database/facturacion.db`, una por empresa | Certificados ARCA y comprobantes en `/srv/storage/frodosoft/<empresa>/` |
| Kinetic | `/srv/storage/kinetic/<slug>/database/kinetic.db`, una por cliente | `/srv/storage/kinetic/<slug>/uploads/` |
| Vet-Admin | Volumen Docker `vet-admin_sqlite_data` (no bind mount — es la excepción) | `/srv/storage/vetadmin/` |

### 6.2 Decisiones tomadas

- **Descubrimiento automático de bases**, no lista fija: el script busca `*.db` bajo `/srv/storage/*/*/database/`. Como se dan de alta clientes seguido (GreenBox el 19/08), una lista hardcodeada se desactualizaría en silencio y dejaría empresas sin backup.
- **`sqlite3 ".backup"`, nunca `cp`**: con WAL activo, copiar el `.db` suelto puede producir un archivo inconsistente que solo se descubre el día que hace falta restaurar.
- **`PRAGMA integrity_check` sobre la copia**, no sobre el original.
- **Retención: 7 diarios + 4 semanales.**
- **La rotación se omite si hubo alguna falla** — para que un problema no vaya borrando los backups buenos mientras genera malos.
- **Destino externo: OneDrive vía `rclone`, con el backend `crypt`** (cifrado de contenido y nombres en el VPS antes de subir). Se eligió OneDrive sobre MEGA porque el backend de MEGA en rclone es community-maintained y más frágil para uso automatizado. El cifrado es obligatorio: los backups contienen historia clínica de pacientes y datos fiscales/certificados de ARCA.

- **Documentos/uploads con `rclone sync` aparte**, no tarball diario: perfil distinto (grandes, casi inmutables, solo se agregan). Con `--backup-dir` para que un borrado accidental no se propague al backup.
- **Configuración del VPS en un tercer script** (`.env` con `JWT_SECRET`, secreto de Mailgun, Nginx, cron, UFW): chico pero irreemplazable, y no está en ningún repo.
- **La máquina entera se cubre con snapshots de Hostinger**, no con un script desde adentro del propio VPS (imagen inconsistente, 96 GB, sin bootloader).

### 6.3 Estado

✅ **Desplegado y andando en el VPS desde el 28/08.** Tres scripts en `/srv/scripts/`, cron diario, copia local en `/srv/backups` + copia cifrada en OneDrive. Cifrado verificado de punta a punta.

Pendiente: la **prueba de restore real** (nunca se restauró nada desde un backup) y activar los snapshots de Hostinger. Ver `vps/backups.md` sección 12.

## 7. Documentos relacionados

- [`proyectos/kinetic.md`](proyectos/kinetic.md) — modelo de referencia multiempresa.
- [`proyectos/facturacion-web.md`](proyectos/facturacion-web.md) — estado actual de Facturacion-Web.
- [`proyectos/facturacion-web-pendientes.md`](proyectos/facturacion-web-pendientes.md) — dominio/HTTPS (ya con dominio activo, falta confirmar HTTPS) y rutas por cliente.
- [`vps/servidor-base.md`](vps/servidor-base.md) — estructura general del VPS.
