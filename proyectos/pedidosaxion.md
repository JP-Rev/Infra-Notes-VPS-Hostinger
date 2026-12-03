# Pedidos Axion — Infraestructura conocida

Documentado el 3 de diciembre de 2026, al terminar la migración desde la intranet Rivara.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS.

## 1. Qué es

App de cliente (mismo nivel que Kinetic, Vet-Admin o Monitoreos, **no** es una herramienta de
administración del VPS).

Pedidos de la **tienda/cafetería de la estación de servicio Axion**, cliente de Rivara. El cliente
arma su pedido desde el celular y lo paga y retira en el mostrador; el personal lo autoriza,
imprime el ticket y lo procesa. El catálogo sale del PDF «Listado de precios» del sistema de la
estación, que el personal sube desde la app.

**No es multiempresa**: una sola instancia, un solo cliente.

**Se usa sin cuenta** (ver sección 10), a diferencia del resto de las apps del VPS.

## 2. Stack

| Capa | Tecnología |
|---|---|
| Frontend | React 18 + Vite + Tailwind, servido por Nginx |
| Backend | Python 3 + FastAPI + `sqlite3` de la stdlib (sin ORM) |
| Base de datos | SQLite en modo WAL, un archivo |
| Contenedores | Docker Compose, **dos** contenedores |
| Reverse proxy | Nginx del host |

## 3. Ubicación

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/pedidosaxion` |
| Storage persistente | `/srv/storage/pedidosaxion/` |
| Repositorio Git | [`JP-Rev/Rivara-PedidosAxion`](https://github.com/JP-Rev/Rivara-PedidosAxion) (rama `main`) |
| Acceso público | `https://pedidosaxion.com.ar/` |

El runbook completo de instalación y migración está en el repo de la app:
`docs/migracion-vps.md`. El contexto para agentes, en su `CLAUDE.md`.

## 4. Contenedores

| Contenedor | Imagen | Puerto host |
|---|---|---|
| `pedidosaxion` | `pedidosaxion-web` | `127.0.0.1:3022` → `80` |
| `pedidosaxion_server` | `pedidosaxion-api` | **no publica** (`8000` interno) |

Son **dos** contenedores, pero el Nginx del host ve **uno solo**: el Nginx del contenedor `web`
sirve el frontend y hace de proxy de `/api/*` hacia la API, quitando el prefijo. Por eso el sitio
del host no rutea `/api` por separado — igual que con Monitoreos, aunque por otro motivo.

La API no publica puerto: se la alcanza por la red interna de Docker, que es la convención
preferida del VPS.

Las imágenes se construyen en el propio VPS (`docker compose up -d --build`). El código vive en
GitHub; lo que **no** está ahí son los datos (`/srv/storage/pedidosaxion/`) ni el `.env`, que
contiene la contraseña del correo (ver secciones 7 y 11).

⚠️ El `docker-compose.yml` **no** tiene `name:` a propósito: el proyecto toma el nombre de la
carpeta. Agregarlo haría que Compose intente crear contenedores nuevos con los mismos
`container_name` y falle.

## 5. Storage

```
/srv/storage/pedidosaxion/
├── database/pedidosaxion.db     ← SQLite de la app (catalogo, usuarios, pedidos)
└── imagenes/*.webp              ← fotos de producto (68 al migrar)
```

Cumple la convención del VPS, así que **entra en los backups automáticos** sin tocar nada: la base
está dentro de `database/` y las fotos quedan bajo `/srv/storage`.

🔴 **Se bind-montea el directorio completo como `/data`, jamás el archivo `.db`.** SQLite necesita
crear `-wal` y `-shm` al lado, y un `.db` montado como archivo suelto se corrompe.

Las fotos van al disco y no a la base. Se guardan por **código de producto** (nombre derivado del
código), así que sobreviven a cada importación del PDF: el catálogo se reemplaza entero pero las
fotos, destacados, ocultos y etiquetas se conservan.

## 6. Nginx y dominio

Archivo: `/etc/nginx/sites-available/pedidosaxion-com-ar`. Copia versionada:
[`../nginx/pedidosaxion-com-ar.conf`](../nginx/pedidosaxion-com-ar.conf).

🔴 **Es la única app del VPS con dominio propio**, y eso tiene una consecuencia que conviene tener
presente: el snippet TLS compartido (`snippets/ssl-origen.conf`) apunta al certificado Origin
emitido para `frodosoft.com.ar` y `*.frodosoft.com.ar`, que **no cubre otro dominio**. Por eso hay
un snippet aparte, [`../nginx/snippets/ssl-origen-pedidosaxion.conf`](../nginx/snippets/ssl-origen-pedidosaxion.conf),
con su propio certificado Origin en `/etc/ssl/cloudflare/pedidosaxion.com.ar.{pem,key}`.

| | |
|---|---|
| Registrador | **NIC.ar** (dominio `.com.ar`) |
| DNS | Cloudflare, zona propia; `A @ → 179.198.127.11` y `CNAME www → pedidosaxion.com.ar`, ambos **proxied** |
| SSL/TLS de la zona | **Full (strict)** — se configura por zona, no se hereda del de `frodosoft.com.ar` |
| Certificado de origen | Cloudflare Origin para `pedidosaxion.com.ar` y `*.pedidosaxion.com.ar`, 15 años |

`www` redirige a la versión sin `www`, y el 80 al 443, como el resto de los sitios.

`client_max_body_size 20M`: lo más pesado que se sube es el PDF del listado de precios (~0,5 MB) y
fotos de producto (la API corta en 10 MB y las achica a 800 px).

Durante la migración la app estuvo un día en `pedidosaxion.frodosoft.com.ar`, con el certificado
wildcard compartido. **Ese subdominio ya no existe**: se eliminó en vez de dejarlo redirigiendo,
porque vivió un día y nadie llegó a guardarlo.

## 7. Backups

Los automáticos del VPS lo cubren sin configuración extra (ver [`../vps/backups.md`](../vps/backups.md)):

| Qué | Script | Dónde aparece |
|---|---|---|
| Base | `backup-databases.sh` | `/srv/backups/daily/<fecha>/pedidosaxion__pedidosaxion.db.gz` |
| Fotos | `backup-storage.sh` | `/srv/backups/storage/actual/pedidosaxion/imagenes/` |
| `.env` (con la contraseña del correo) | `backup-config.sh` | tarball de configuración |

El `.env` de esta app **sí tiene un secreto** (`SMTP_PASSWORD`), a diferencia de las otras: es la
contraseña de la casilla de correo de Rivara. Está en `/srv/docker/pedidosaxion/.env` con
`chmod 600` y lo respalda `backup-config.sh`.

Para una copia manual de la base **nunca** usar `cp` con la app corriendo:

```bash
cd /srv/docker/pedidosaxion
docker compose exec api python -m app.exportar /data/copia.db   # VACUUM INTO + filas por tabla
docker compose exec api python -m app.exportar --conteos        # solo las filas por tabla
```

## 8. Actualizar la app

```bash
cd /srv/docker/pedidosaxion
git pull
docker compose up -d --build
docker compose ps && curl -s http://127.0.0.1:3022/api/health
```

Las migraciones de esquema son automáticas al arrancar (`backend/app/db.py`). Si solo cambió el
`.env`, alcanza con `docker compose up -d` (sin `--build`).

## 9. Variables de entorno

Todo sale del `.env` (plantilla comentada en `.env.example` del repo).

| Variable | Valor en el VPS |
|---|---|
| `PUBLIC_URL` | `https://pedidosaxion.com.ar` (va en los links de los mails) |
| `COOKIE_SECURE` | `true` |
| `WEB_BIND` / `WEB_PORT` | `127.0.0.1` / `3022` |
| `DATA_DIR` | `/srv/storage/pedidosaxion` |
| `DB_PATH` / `IMAGES_DIR` | `/data/database/pedidosaxion.db` / `/data/imagenes` |
| `SMTP_SECURITY` / `SMTP_HOST` / `SMTP_PORT` | `starttls` / `smtp.office365.com` / `587` |
| `SMTP_USER` / `MAIL_FROM` | `rivaras-a@rivara.com.ar` (tienen que coincidir) |
| `SMTP_PASSWORD` | 🔴 secreto, solo en el servidor |
| `MAIL_NETWORK` | `mail_net` |

🔴 `WEB_BIND=127.0.0.1` es lo único que mantiene el puerto fuera de internet: **UFW no protege los
puertos que publica Docker**. Si alguien lo cambia a `0.0.0.0`, la app queda expuesta por IP pelada
salteando Cloudflare.

## 10. Ingreso: la app se usa sin cuenta

A diferencia del resto de las apps del VPS, **el cliente no necesita registrarse**: el catálogo,
la lista de precios y el alta de pedidos son públicos. El pedido guarda el nombre que escribe el
cliente y queda con `user_id` en NULL.

El login quedó para el **personal del mostrador** (rol `admin`: Órdenes, Procesadas, Productos y
Usuarios) y, opcionalmente, para el cliente que quiera que su pedido salga a nombre de su usuario.

Como el registro era lo único que separaba el mostrador de internet, el alta de pedidos **sin
cuenta** tiene un tope de **20 por hora por IP**. Es holgado a propósito: varios clientes en el
wifi del local comparten la misma IP pública.

La IP real del visitante llega en `CF-Connecting-IP` (Cloudflare). Sin eso, todos compartirían la
IP de Cloudflare y los límites bloquearían a todo el mundo a la vez.

## 11. Correo saliente — la excepción del VPS

🔴 **Esta app NO usa el relay `mail` compartido**, y es la única.

El requisito del cliente es que los mails salgan de `rivaras-a@rivara.com.ar`, y el relay del VPS
sale por Mailgun, que **rechaza** cualquier remitente que no sea `@mail.frodosoft.com.ar` (ver
[`../vps/mail.md`](../vps/mail.md)). Así que la app habla directo con el SMTP de Microsoft 365 de
esa casilla, autenticada con usuario y contraseña, validando el certificado del servidor.

El contenedor de la API **sigue conectado a `mail_net`** aunque hoy no la use: así, volver al relay
es cambiar seis líneas del `.env`, sin tocar el compose.

Para probar el correo (un fallo de envío **no se ve**: sale en background y solo se loguea):

```bash
cd /srv/docker/pedidosaxion
docker compose exec api python -m app.probar_mail destino@ejemplo.com
```

### ⏳ Pendiente con fecha: fin de diciembre de 2026

**Microsoft apaga la autenticación básica de SMTP AUTH a fin de diciembre de 2026.** Cuando pase,
esta configuración deja de funcionar y los mails de bienvenida y de recuperación de contraseña
van a fallar **en silencio**. Los dos reemplazos, por orden de preferencia:

1. **Mailgun con el dominio de Rivara**: dar de alta `rivara.com.ar` (o `mail.rivara.com.ar`) en
   Mailgun, sus TXT de SPF/DKIM en el DNS de Rivara, y un relay propio para esta app. Preferible a
   tocar el relay compartido con `sender_dependent_relayhost_maps`, del que dependen las otras apps.
2. **OAuth2**: app registrada en Entra ID con `Mail.Send` acotado a ese buzón por Application
   Access Policy, y el mailer pasando a XOAUTH2 o a Graph `/sendMail`.

Si los mails dejan de llegar en enero, **mirar esto primero**.

## 12. Migración desde la intranet (histórico)

Hasta el 2 de diciembre de 2026 la app corría en la intranet Rivara (`192.168.0.200:1013`, HTTP,
datos en `/storage/pedidosaxion`, relay `notificador`). Se migró en dos días siguiendo el mismo
camino que Monitoreos.

Los datos se pasaron con `python -m app.exportar` (`VACUUM INTO`, consistente con la app viva) y un
`tar` de las fotos, comparando las filas por tabla de los dos lados: **13 tablas con conteos
idénticos** (832 productos, 68 fotos, 2 usuarios, 5 pedidos, 7 destacados, 6 etiquetas).

Cosas que hubo que resolver, además de lo ya dicho sobre correo y dominio:

- **IP real del visitante**: se agregó `CF-Connecting-IP` antes de migrar. Sin eso el límite de
  intentos de login habría bloqueado a todos los usuarios a la vez detrás de Cloudflare.
- **DNS interno de Rivara**: las PCs de la oficina no resolvían el nombre nuevo porque su servidor
  DNS (`192.168.0.22`) tenía cacheado el `NXDOMAIN` de una consulta anterior al alta. Se resuelve
  solo al vencer el caché negativo, o con `dnscmd /clearcache` en ese servidor. No afecta a los
  clientes, que entran desde fuera de la red.

La intranet quedó apagada el 03/12/2026.

## 13. Diferencias con el resto de las apps del VPS

| | Pedidos Axion | El resto |
|---|---|---|
| Dominio | propio (`pedidosaxion.com.ar`), con certificado Origin y snippet TLS propios | subdominio de `frodosoft.com.ar`, certificado wildcard compartido |
| Correo | SMTP de Microsoft 365 del cliente, autenticado | relay `mail` compartido, sin credenciales |
| Ingreso | **sin cuenta** para el cliente | login obligatorio |
| Backend | Python / FastAPI | Node.js |
| Secretos en el `.env` | sí (`SMTP_PASSWORD`) | no |

## 14. Advertencias críticas

- 🔴 Bind-montar el **directorio** de datos, jamás el `.db`.
- 🔴 No copiar el `.db` con `cp` en vivo: `docker compose exec api python -m app.exportar`.
- 🔴 `WEB_BIND=127.0.0.1`: UFW no protege los puertos que publica Docker.
- 🔴 El certificado wildcard de frodosoft **no** sirve para este dominio.
- 🔴 `SMTP_PASSWORD` nunca al repo: solo en el `.env` del servidor, con `chmod 600`.
- Healthchecks con `127.0.0.1`, nunca `localhost`.
- `COOKIE_SECURE=true` solo con HTTPS: por `http://` la sesión no persiste.
- Sin `name:` en el compose.

## 15. Pendientes

- **Correo antes de fin de diciembre de 2026** (sección 11). Es el único con fecha.
- Un «Failed to fetch» al aplicar el PDF del listado de precios que apareció alguna vez en la
  intranet y nunca se diagnosticó. Si pasa en el VPS, pedir
  `docker compose logs --tail=60 api web` **justo después** del error.
- Quitar el puerto 1013 de la tabla del contrato de la intranet (`Rivara-Infraestructura`,
  `docs/contrato-despliegue-apps.md` §1), que ya no se usa.
