# Monitoreos — Infraestructura y Deploy

Estado al 10 de septiembre de 2026, durante la migración desde la intranet
Rivara al VPS. Documento de contexto para administración del proyecto o para
entregar a otra IA/administrador.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para los
> datos generales del VPS y [`../vps/https.md`](../vps/https.md) para cómo se
> sirve el HTTPS.

## 1. Qué es Monitoreos

Monitoreo semanal de lotes agrícolas de la Compañía Agrícola Rivara. Cada
semana un ingeniero recorre sus lotes y por cada uno registra tres decisiones
—enfermedades, insectos, malezas: **aplicar sí o no**— más observaciones y
fotos opcionales. El calendario (día, semana, mes) muestra qué se visitó y qué
quedó pendiente.

Nueve ingenieros la usan desde el teléfono. 106 campos, 418 lotes. Es una PWA:
en Android se instala desde Chrome.

**No es multi-tenant**: una sola instancia, un solo cliente.

## 2. Ubicación y repositorio

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/monitoreos-rivara` |
| Repositorio Git | `JP-Rev/Frodosoft-Monitoreos` |
| Storage persistente | `/srv/storage/monitoreos-rivara/` |
| URL pública | `https://monitoreos.frodosoft.com.ar` |

## 3. Stack tecnológico

| Capa | Tecnología |
|---|---|
| Frontend | React 19 + Vite, CSS plano, sin router |
| Backend | Node.js 22 + Express 4 + `better-sqlite3` (sin ORM) |
| Base de datos | SQLite, un archivo |
| Contenedores | Docker Compose, **un solo contenedor** |
| Reverse proxy | Nginx (host) |

La imagen es `node:22-slim` y **no** Alpine: `better-sqlite3` es nativo y para
musl casi nunca hay binario precompilado, así que en Alpine termina compilando
desde fuente.

## 4. Arquitectura: un contenedor, no dos

A diferencia de Kinetic y Vet-Admin, que separan `client` y `server`, acá el
**mismo Express sirve el build de Vite y las rutas `/api`**. Un repo, un
contenedor, un puerto.

| Contenedor | Función |
|---|---|
| `monitoreos-rivara` | Express: estáticos + `/api` + SQLite. `127.0.0.1:3021:80` |

Consecuencia para Nginx: no hay que rutear `/api/` aparte, va todo al mismo
`proxy_pass`.

## 5. Flujo de un request

```
Browser → https://monitoreos.frodosoft.com.ar/api/agenda
  → Cloudflare (termina el HTTPS del navegador)
    → Nginx host (:443, certificado de origen) → 127.0.0.1:3021
      → monitoreos-rivara (Express) → SQLite /data/database/monitoreos.db
```

Sin stripeo de path: es un subdominio propio, no una ruta bajo
`frodosoft.com.ar`, así que el `proxy_pass` va **sin** trailing slash.

## 6. Storage persistente

```
/srv/storage/monitoreos-rivara/
├── database/monitoreos.db     ← SQLite (+ los hermanos -wal y -shm)
└── fotos/AAAA-MM/             ← fotos de los monitoreos
```

Se bind-montea el **directorio** completo como `/data`, jamás el archivo `.db`:
SQLite necesita crear `-wal` y `-shm` al lado, y un `.db` montado como archivo
se corrompe cuando SQLite lo reemplaza.

El subdirectorio `database/` sigue la convención de Kinetic, que es donde el
backup del servidor busca las bases de las apps.

Las fotos van al disco y **no** a la base: un `.db` con blobs de 3 MB por foto
se vuelve inmanejable para el backup en caliente.

## 7. Variables de entorno

Archivo: `/srv/docker/monitoreos-rivara/.env` (gitignoreado, `chmod 600`).
Plantilla comentada en `.env.example` del repo.

| Variable | Valor |
|---|---|
| `JWT_SECRET` | generado en el VPS con `openssl rand -base64 48`. **Propio de esta app**, no compartido con nada |
| `COOKIE_SECURE` | `true` (solo `false` para probar por `http://localhost`) |
| `CLIENT_PORT` | `3021` |
| `DB_FILE` | `database/monitoreos.db` (relativo al directorio de datos) |
| `ADMIN_EMAIL` / `ADMIN_PASSWORD` | usuario de emergencia, solo para el arranque en frío. **Vaciar** después del primer ingreso: mientras estén definidos, la contraseña se reescribe en cada arranque |
| `SMTP_*` | opcional, para el recordatorio de los lunes (ver §9) |

`TZ=America/Argentina/Buenos_Aires` está fijo en el compose y **no hay que
sacarlo**: el planificador usa la hora local del contenedor, y sin `TZ` el
recordatorio de las 7 saldría a las 4 de la mañana.

## 8. Ingreso

**Email y contraseña propias de la app.** No hay SSO ni alta automática: el que
entra tiene que existir en la base, y un ingeniero nuevo lo da de alta un admin
desde *Configuración → Usuarios*.

Hasta la migración, la app aceptaba la cookie del portal de la intranet Rivara
(`rivara_he`): cualquier JWT firmado con `JWT_SECRET` daba sesión, creando el
usuario si no existía. Razonable en una intranet cerrada, una puerta de más en
internet — se sacó al migrar.

Las contraseñas son hashes de bcrypt: nadie, tampoco un admin, puede verlas. Un
admin puede *restablecerla* (genera una provisoria, la muestra una sola vez) o
*quitarla* (esa persona deja de poder entrar, conservando sus monitoreos).

## 9. Correo saliente

Usa el relay compartido del VPS (contenedor `mail`, Postfix → Mailgun) por la
red `mail_net`:

```
SMTP_HOST=mail
SMTP_PORT=25
SMTP_FROM=noreply@mail.frodosoft.com.ar
```

Sin usuario ni contraseña: el relay confía en quien esté en esa red. El
remitente **tiene que ser** `@mail.frodosoft.com.ar`, el único dominio que ese
Postfix acepta (`ALLOWED_SENDER_DOMAINS`).

⚠️ `localhost:2525` **no sirve** desde adentro de un contenedor: ese puerto está
publicado solo en el loopback del host.

Sin `SMTP_*` la app funciona igual — el aviso de lotes sin monitorear aparece
adentro de la aplicación y solo no se manda el mail.

## 10. Nginx del host

Archivo: `/etc/nginx/sites-available/monitoreos-frodosoft`, versionado en el
repo de la app (`nginx/monitoreos-frodosoft.conf`), igual que hace Vet-Admin.

```bash
cp /srv/docker/monitoreos-rivara/nginx/monitoreos-frodosoft.conf \
   /etc/nginx/sites-available/monitoreos-frodosoft
ln -s /etc/nginx/sites-available/monitoreos-frodosoft \
      /etc/nginx/sites-enabled/monitoreos-frodosoft
nginx -t && systemctl reload nginx
```

Molde estándar del VPS: redirect `:80 → :443`, `listen 443 ssl http2` (nginx
1.24, no `http2 on;`), `include snippets/ssl-origen.conf`, un solo `location /`.

**Una diferencia con el resto de los sitios: `client_max_body_size 100M`**, no
50M. La ficha sube hasta 8 fotos de 12 MB en un solo POST multipart; con 50M la
carga se cae con 413 y en la pantalla se lee como «no se pudo guardar», sin
decir que el que cortó fue el proxy.

## 11. Despliegue y actualización

```bash
cd /srv/docker/monitoreos-rivara
git pull
docker compose up -d --build
docker compose ps        # tiene que decir (healthy), no starting ni unhealthy
```

El healthcheck usa `127.0.0.1` y no `localhost`: `localhost` resuelve a `::1`
contra un server IPv4 y el contenedor queda `unhealthy` para siempre.

Las migraciones de esquema corren solas al arrancar (`migrate()`) y son
idempotentes.

## 12. Backup

La base **nunca** se copia con `cp` estando viva: SQLite puede estar a mitad de
una escritura y la copia sale corrupta sin avisar.

```bash
docker exec monitoreos-rivara node -e "
  const D=require('better-sqlite3');const d=new D('/data/database/monitoreos.db');
  d.exec(\"VACUUM INTO '/data/backup-\$(date +%F).db'\")"
```

`VACUUM INTO` además compacta. Las fotos son archivos comunes y entran en el
mismo rsync del árbol `/srv/storage`.

## 13. CloudBeaver

La base es un archivo SQLite en
`/srv/storage/monitoreos-rivara/database/monitoreos.db`. Para verla desde el
CloudBeaver que ya corre, se le agrega un bind mount:

```yaml
    volumes:
      - cloudbeaver_workspace:/opt/cloudbeaver/workspace
      - facturacion-web_sqlite_data:/db/facturacion-web
      # Bind mount y no volumen: esta base vive en /srv/storage.
      - /srv/storage/monitoreos-rivara/database:/db/monitoreos
```

Después, nueva conexión SQLite → `/db/monitoreos/monitoreos.db`.

⚠️ **La base está en modo WAL**: un montaje de solo lectura no alcanza, SQLite
necesita poder crear `-shm` y `-wal`. Va **rw**, con lo que eso implica (ver las
advertencias de CloudBeaver en
[`facturacion-web-pendientes.md`](facturacion-web-pendientes.md) §4).

## 14. Migración desde la intranet (histórico)

Hasta septiembre de 2026 la app corría en la intranet Rivara, en
`http://192.168.0.200:1008`, sobre HTTP plano y con el ingreso atado al portal.
En la migración:

- Se sacó el ingreso por la cookie del portal y `autoProvisionar()`.
- La cookie de sesión pasó a `monitoreos_ses`, con `secure`.
- `JWT_SECRET` nuevo, generado en el VPS. Eso cierra las sesiones abiertas; las
  contraseñas sobreviven, son hashes de bcrypt en la base.
- El puerto pasó de `1008:80` a `127.0.0.1:3021:80`.
- La base y las fotos viajaron con `VACUUM INTO` + `tar`, comparando los
  conteos de cada tabla de los dos lados.

El runbook completo está en `docs/migracion-vps.md` del repo de la app.

## 15. Advertencias críticas

- ❌ **Nunca** bind-montear el archivo `.db`, solo el directorio.
- ❌ No copiar la base con `cp` estando viva — `VACUUM INTO`.
- ⚠️ El healthcheck va con `127.0.0.1`, jamás `localhost`.
- ⚠️ `client_max_body_size` de este sitio es 100M por las fotos (§10).
- ⚠️ Vaciar `ADMIN_EMAIL`/`ADMIN_PASSWORD` del `.env` después del primer
  ingreso.
- ⚠️ Los ingenieros que vienen de la intranet tienen emails con prefijo `111`
  y varios sin contraseña: sin el portal, ese email **es** el usuario con el
  que entran. Corregirlos desde *Configuración → Usuarios* antes de generarles
  la contraseña.

## 16. Mapa rápido

```
APP:              /srv/docker/monitoreos-rivara
STORAGE:          /srv/storage/monitoreos-rivara/database/monitoreos.db
                  /srv/storage/monitoreos-rivara/fotos/
CONTENEDOR:       monitoreos-rivara (127.0.0.1:3021:80)
RED:              mail_net (solo para el relay de correo)
NGINX:            /etc/nginx/sites-enabled/monitoreos-frodosoft
URL:              https://monitoreos.frodosoft.com.ar
GIT:              JP-Rev/Frodosoft-Monitoreos
```
