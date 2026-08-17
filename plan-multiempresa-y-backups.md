# Plan: multiempresa real por proyecto, storage y backups

Punto de partida al 17 de agosto de 2026: ya hay dominio (`frodosoft.com.ar`) funcionando (usado en `proyectos/kinetic.md`). Este documento junta, en un solo lugar, la revisión pendiente de los tres proyectos alojados en el VPS, el reordenamiento de `/srv/storage` y el plan de backups. Es un documento de trabajo — se va a ir marcando qué está hecho y qué falta.

## 1. Estado por proyecto

| Proyecto | Multiempresa hoy | Modelo de DB | Objetivo |
|---|---|---|---|
| **Kinetic** | ✅ Sí, real | Una SQLite **por cliente**, un stack Docker completo por cliente (`kinetic_<slug>_server` + `kinetic_<slug>_client`) | Es el modelo de referencia — ver `proyectos/kinetic.md` |
| **Facturacion-Web** | ⚠️ Parcial | Todos los emisores (`Emitter`) viven en **una sola SQLite compartida** (`facturacion-web_sqlite_data`) | Pasar a una DB por empresa, igual que Kinetic |
| **Vet-Admin** | ❓ A relevar | ❓ A relevar | Multiempresa con DB por cliente desde el arranque |

## 2. Facturacion-Web → split de base de datos

Hoy: una sola base (`/var/lib/docker/volumes/facturacion-web_sqlite_data/_data/facturacion.db`) con todos los `Emitter` mezclados — ver `proyectos/facturacion-web.md`. Pasar al modelo de Kinetic implica varias decisiones de arquitectura, no solo mover archivos:

### 2.1 Preguntas de diseño a resolver (bloquean el trabajo de código)

- **¿Un contenedor por empresa (como Kinetic) o un solo backend que abre distintos archivos SQLite según el slug de la URL?** Kinetic levanta un stack Docker completo por cliente; Facturacion-Web hoy es un único `facturacion_server` para todos. Cambiar al modelo Kinetic implica generar un `docker-compose.yml` por empresa (como `clientes/<slug>/` en Kinetic) y automatizar el alta de un nuevo cliente.
- **¿Cómo se migran los datos existentes?** Hay que particionar cada tabla (`Client`, `Invoice`, `InvoiceItem`, `InvoiceFile`, `Payment`, `PointOfSale`, `WsaaToken`, `Product`) por `emitterId`/`Emitter`, crear una SQLite nueva por empresa con el mismo schema (`prisma migrate deploy`) y volcar solo las filas de esa empresa. Requiere un script de migración con verificación (`PRAGMA integrity_check`) antes de dar de baja la base compartida.
- **Rutas y Nginx.** Pasar de `location /` + `location /api/` genéricos a algo como `location /frodosoft/<slug>/` con trailing-slash stripping (mismo patrón que `proyectos/kinetic.md` sección 10).

### 2.2 Esto es trabajo de código, no solo de infra

El split de la base y el cambio de arquitectura del backend viven en el repo `JP-Rev/Facturacion-Web`, no en este repo de infraestructura. Este repo (`Infra-Notes-VPS-Hostinger`) documenta el resultado (como ya hace con Kinetic), pero el código (Prisma, rutas, Dockerfile) hay que tocarlo en el otro repo.

### 2.3 Checklist (nada ejecutado todavía)

- [ ] Decidir el modelo de contenedores (uno por empresa vs. multi-tenant en un solo backend).
- [ ] Listar los `Emitter` actuales en la base compartida (`sqlite3 ... "SELECT id, name FROM Emitter;"`).
- [ ] Escribir y probar el script de partición de datos por empresa.
- [ ] Adaptar Prisma/backend al nuevo modelo elegido.
- [ ] Nuevo esquema de Nginx (`/frodosoft/<slug>/`, como Kinetic).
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

## 4. Nginx — auditoría pendiente

Chequear, para los tres proyectos, que todo el tráfico público entra por Nginx (puerto 80/443) y que ningún contenedor expone puerto directo a Internet (todos deben publicar solo en `127.0.0.1`):

- [ ] Confirmar `server_name` correcto (`frodosoft.com.ar` / `www.frodosoft.com.ar`) en el/los sitios de Nginx.
- [ ] Confirmar HTTPS activo (certbot) para el dominio — pendiente heredado de `proyectos/facturacion-web-pendientes.md`.
- [ ] El archivo `/etc/nginx/sites-available/facturacion-web` hoy contiene bloques de **Facturacion-Web y de Kinetic** a la vez (ver `proyectos/kinetic.md` sección 10) — evaluar renombrarlo a algo más genérico (ej. `frodosoft`) ya que dejó de ser específico de un solo proyecto.
- [ ] Cuando Vet-Admin esté armado, sumar sus `location` al mismo esquema (subcarpeta por cliente si es multiempresa por path, o su propio server block si usa subdominio).
- [ ] `nginx -t` y revisión manual de que no quedó ningún `proxy_pass` apuntando a un puerto expuesto públicamente por error.

## 5. Vet-Admin — a relevar

Sin datos todavía. Antes de planificar su infraestructura hace falta saber:

- ¿Existe ya el repo/código, o se arranca de cero?
- ¿Ya corre en algún lado (otro servidor, local), o se despliega directo en este VPS?
- ¿Se puede armar directamente con el modelo de Kinetic (DB por cliente, stack Docker por cliente), o tiene requisitos distintos?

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
