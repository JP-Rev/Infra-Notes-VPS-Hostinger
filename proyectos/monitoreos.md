# Monitoreos — Infraestructura conocida

Relevado el 11 de septiembre de 2026 a partir del sitio de Nginx y de `docker ps` del VPS, y completado el 16/09 con la documentación de la migración desde la intranet Rivara.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS.

## 1. Qué es

App de cliente (mismo nivel que Kinetic o Vet-Admin, **no** es una herramienta de administración del VPS).

Monitoreo semanal de lotes agrícolas de la **Compañía Agrícola Rivara**. Cada semana un ingeniero recorre sus lotes y por cada uno registra tres decisiones —enfermedades, insectos, malezas: **aplicar sí o no**— más observaciones y fotos opcionales. Un calendario (día, semana, mes) muestra qué se visitó y qué quedó pendiente.

Nueve ingenieros la usan desde el teléfono; 106 campos y 418 lotes. Es una PWA: en Android se instala desde Chrome. Por eso la carga de fotos pesada — hasta 8 imágenes de 12 MB en un solo envío (ver sección 6).

**No es multiempresa**: una sola instancia, un solo cliente.

## 2. Stack

| Capa | Tecnología |
|---|---|
| Frontend | React 19 + Vite, CSS plano, sin router |
| Backend | Node.js 22 + Express 4 + `better-sqlite3` (sin ORM) |
| Base de datos | SQLite, un archivo |
| Contenedores | Docker Compose, **un solo contenedor** |
| Reverse proxy | Nginx del host |

La imagen base es `node:22-slim` y **no** Alpine a propósito: `better-sqlite3` es nativo y para musl casi nunca hay binario precompilado, así que en Alpine termina compilando desde fuente en cada build.

## 3. Ubicación

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/monitoreos-rivara` |
| Storage persistente | `/srv/storage/monitoreos-rivara/` |
| Repositorio Git | [`JP-Rev/Frodosoft-Monitoreos`](https://github.com/JP-Rev/Frodosoft-Monitoreos) |
| Acceso público | `https://monitoreos.frodosoft.com.ar/` |

## 4. Contenedor

| Contenedor | Imagen | Puerto host |
|---|---|---|
| `monitoreos-rivara` | `monitoreos-rivara:local` | `127.0.0.1:3021` → `80` |

**Un solo contenedor**, a diferencia del resto de las apps del VPS: el mismo Express sirve el frontend **y** las rutas `/api`. Por eso el sitio de Nginx no necesita rutear `/api/` por separado — va todo al mismo `proxy_pass`.

La imagen es `:local`, o sea **construida en el propio VPS** con `docker compose up -d --build`, no traída de un registry. Eso está bien porque el código vive en GitHub (`JP-Rev/Frodosoft-Monitoreos`): si se pierde el VPS, se clona el repo y se reconstruye.

⚠️ Lo que **no** está en el repo son los datos (`/srv/storage/monitoreos-rivara/`) ni el `.env` si lo hubiera — eso lo cubren los backups, ver sección 7.

## 5. Storage

```
/srv/storage/monitoreos-rivara/
├── database/                       ← SQLite de la app
├── fotos/<AAAA-MM>/*.png           ← fotos subidas, agrupadas por mes
└── backup-antes-de-emails.db       ← backup manual suelto (ver seccion 7)
```

Cumple la convención del VPS (todo bajo `/srv/storage/`), así que **entra en los backups automáticos**. Ver sección 7.

🔴 **Se bind-montea el directorio completo como `/data`, jamás el archivo `.db`.** SQLite necesita crear `-wal` y `-shm` al lado del archivo, y un `.db` montado como archivo suelto se corrompe cuando SQLite lo reemplaza.

Las fotos van al disco y **no** a la base: un `.db` con blobs de 3 MB por foto se vuelve inmanejable para el backup en caliente.

## 6. Nginx

Archivo: `/etc/nginx/sites-available/monitoreos-frodosoft`. Copia versionada: [`../nginx/monitoreos-frodosoft.conf`](../nginx/monitoreos-frodosoft.conf).

El original vive en el repo de la app (`/srv/docker/monitoreos-rivara/nginx/`); la copia de este repo está para tener el inventario completo del VPS en un solo lugar.

Detalle propio: `client_max_body_size 100M` en vez de los 50M del resto, por la carga de fotos. Con 50M, subir 5 fotos de teléfono se caía con `413` y en la app se veía como "no se pudo guardar", sin indicar que el que cortaba era el proxy.

⚠️ **Cloudflare corta en 100 MB** en el plan gratuito, así que ese es el techo real aunque Nginx permita más.

## 7. Backups

| Qué | ¿Respaldado? |
|---|---|
| `database/*.db` | ✅ Snapshot consistente con `sqlite3 .backup` |
| `fotos/**` | ✅ Sync incremental a OneDrive cifrado |
| `backup-antes-de-emails.db` | ✅ **Desde el 11/09** — antes no, ver abajo |

### 🔴 Agujero encontrado y corregido (11/09)

`backup-antes-de-emails.db` está en la **raíz** de la carpeta del proyecto, no dentro de `database/`. Eso lo dejaba fuera de **los dos** scripts de backup:

- `backup-databases.sh` solo buscaba `.db` dentro de una carpeta `database/`.
- `backup-storage.sh` excluye todos los `*.db` a propósito, para no copiar bases en crudo mientras la app escribe.

Resultado: un `.db` suelto en cualquier otro lado **no lo respaldaba nadie**, y nada avisaba de eso.

Corregido en `backup-databases.sh`: ahora busca **todas** las bases bajo `/srv/storage`, sin exigir la carpeta `database/`. Verificado que las etiquetas de las bases existentes no cambiaron y que el archivo suelto restaura con `integrity_check: ok`.

⚠️ **Convención igual:** las bases nuevas van en `<proyecto>/database/`. El fix es una red de seguridad, no una licencia para dejar bases sueltas.

## 8. Actualizar la app

```bash
cd /srv/docker/monitoreos-rivara
git pull origin main
docker compose up -d --build
```

Después conviene confirmar que levantó, porque un build que rompe el arranque deja el contenedor reiniciándose sin que nada avise (le pasó a Facturacion-Web en agosto con `prisma db push`):

```bash
docker compose ps
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:3021/
```

## 9. Variables de entorno

Archivo: `/srv/docker/monitoreos-rivara/.env` (gitignoreado, `chmod 600`). Plantilla comentada en el `.env.example` del repo.

| Variable | Valor |
|---|---|
| `JWT_SECRET` | generado en el VPS con `openssl rand -base64 48`. **Propio de esta app**, no compartido con ninguna otra |
| `COOKIE_SECURE` | `true` (solo `false` para probar por `http://localhost`) |
| `CLIENT_PORT` | `3021` |
| `DB_FILE` | `database/monitoreos.db` (relativo al directorio de datos) |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` | usuario de emergencia, solo para el arranque en frío |
| `SMTP_*` | opcional, para el recordatorio semanal (ver 6d) |

⚠️ **Vaciar `ADMIN_EMAIL`/`ADMIN_PASSWORD` después del primer ingreso**: mientras estén definidos, la contraseña se reescribe en cada arranque.

🔴 **`TZ=America/Argentina/Buenos_Aires` está fijo en el compose y no hay que sacarlo.** El planificador usa la hora local del contenedor; sin `TZ` el recordatorio de las 7 saldría a las 4 de la mañana. Mismo problema que tienen los recordatorios de Vet-Admin — ver [`vet-admin.md`](vet-admin.md) sección 9.

## 10. Ingreso y correo saliente

**Email y contraseña propias de la app.** No hay SSO ni alta automática: el que entra tiene que existir en la base, y a un ingeniero nuevo lo da de alta un admin desde *Configuración → Usuarios*. Las contraseñas son hashes de bcrypt — nadie, tampoco un admin, puede verlas; un admin puede *restablecerla* (genera una provisoria y la muestra una sola vez) o *quitarla* (esa persona deja de poder entrar, conservando sus monitoreos).

Hasta la migración la app aceptaba la cookie del portal de la intranet Rivara (`rivara_he`): cualquier JWT firmado con `JWT_SECRET` daba sesión, creando el usuario si no existía. Razonable en una intranet cerrada, una puerta de más en internet — se sacó al migrar.

El correo sale por el **relay SMTP compartido del VPS** (contenedor `mail`, Postfix → Mailgun) por la red `mail_net`, igual que Kinetic y Vet-Admin:

```
SMTP_HOST=mail
SMTP_PORT=25
SMTP_FROM=noreply@mail.frodosoft.com.ar
```

Sin usuario ni contraseña: el relay confía en quien esté en esa red. El remitente **tiene que ser** `@mail.frodosoft.com.ar`, el único dominio que ese Postfix acepta. ⚠️ `localhost:2525` **no sirve** desde adentro de un contenedor: ese puerto está publicado solo en el loopback del host. Detalle completo en [`../vps/mail.md`](../vps/mail.md).

Sin `SMTP_*` la app funciona igual — el aviso de lotes sin monitorear aparece dentro de la aplicación y solo no se manda el mail.

## 11. CloudBeaver

Para ver esta base desde el CloudBeaver que ya corre, se le agrega un bind mount (y no un volumen: esta base vive en `/srv/storage`):

```yaml
      - /srv/storage/monitoreos-rivara/database:/db/monitoreos
```

Después, nueva conexión SQLite → `/db/monitoreos/monitoreos.db`.

⚠️ **La base está en modo WAL**: un montaje de solo lectura no alcanza, SQLite necesita poder crear `-shm` y `-wal`. Va **rw**, con lo que eso implica — cualquier cambio impacta la app en vivo.

## 12. Migración desde la intranet (histórico)

Hasta septiembre de 2026 la app corría en la intranet Rivara, en `http://192.168.0.200:1008`, sobre HTTP plano y con el ingreso atado al portal. En la migración:

- Se sacó el ingreso por la cookie del portal y el alta automática de usuarios.
- La cookie de sesión pasó a `monitoreos_ses`, con `secure`.
- `JWT_SECRET` nuevo, generado en el VPS. Eso cierra las sesiones abiertas; las contraseñas sobreviven, son hashes de bcrypt en la base.
- El puerto pasó de `1008:80` a `127.0.0.1:3021:80`.
- La base y las fotos viajaron con `VACUUM INTO` + `tar`, comparando los conteos de cada tabla de los dos lados.

El runbook completo está en `docs/migracion-vps.md` del repo de la app.

⚠️ Los ingenieros que vienen de la intranet tienen emails con prefijo `111` y varios sin contraseña: sin el portal, ese email **es** el usuario con el que entran. Corregirlos desde *Configuración → Usuarios* antes de generarles la contraseña.

## 13. Diferencias con el resto de las apps del VPS

| | Kinetic / Vet-Admin / Facturacion-Web | Monitoreos |
|---|---|---|
| Contenedores | `client` + `server` separados | **uno solo** (Express sirve todo) |
| Multiempresa | Kinetic y Facturacion-Web: sí, por cliente | No, instancia única |
| Imagen | Construida en el VPS desde el repo clonado | igual (`:local`) |
| Subida de archivos | 50M | 100M (fotos) |

## 14. Advertencias críticas

- ❌ **Nunca** bind-montear el archivo `.db`, solo el directorio (sección 5).
- ❌ No copiar la base con `cp` estando viva — `VACUUM INTO` (sección 7).
- ⚠️ El healthcheck va con `127.0.0.1`, jamás `localhost`: `localhost` resuelve a `::1` contra un server IPv4 y el contenedor queda `unhealthy` para siempre.
- ⚠️ `client_max_body_size` de este sitio es 100M por las fotos (sección 6).
- ⚠️ Vaciar `ADMIN_EMAIL`/`ADMIN_PASSWORD` del `.env` después del primer ingreso (sección 9).
- ⚠️ No sacar `TZ` del compose (sección 9).

## 15. Pendientes

- [x] ~~Confirmar dónde está el repositorio Git~~ — `JP-Rev/Frodosoft-Monitoreos` (11/09).
- [x] ~~Confirmar qué monitorea y de qué cliente es~~ — monitoreo semanal de lotes agrícolas de la Compañía Agrícola Rivara (16/09, sección 1).
- [ ] Revisar si `backup-antes-de-emails.db` sigue haciendo falta. Por el nombre y la fecha es el respaldo manual que se tomó antes de sumar el envío de mail (sección 10), o sea de una migración ya terminada: conviene borrarlo o moverlo fuera de `/srv/storage/` — ocupa lugar en cada backup diario sin aportar. Confirmarlo con el repo de la app antes de borrar.
- [ ] Si alguna vez pasa a multiempresa: `name:` explícito en cada `docker-compose.yml` por cliente, ver [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) sección 0b.
