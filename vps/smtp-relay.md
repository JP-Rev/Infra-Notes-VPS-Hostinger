# SMTP Relay compartido (Mailgun) — para todas las apps del VPS

Documento de referencia único para **cualquier app alojada en este VPS** (Facturacion-Web/Frodosoft, Kinetic, Vet-Admin, o una futura) que necesite mandar mail transaccional (recuperación de contraseña, notificaciones, etc.). Si estás en la sesión de Claude Code de una de esas apps y necesitás mandar un mail, **esto es lo que necesitás saber, no hace falta reinventar nada por app**.

## Qué es

Un contenedor Postfix (`boky/postfix`) corriendo en `/srv/docker/smtp-relay` que actúa de "smart host": recibe mail por SMTP simple desde cualquier proceso del VPS y lo reenvía autenticado hacia Mailgun. Así ninguna app necesita guardar las credenciales de Mailgun por separado — solo le habla al relay.

Compose versionado acá: [`smtp-relay/docker-compose.yml`](smtp-relay/docker-compose.yml).

## Dominio y remitente — LEER ANTES DE CODEAR

- Dominio verificado en Mailgun: **`mail.frodosoft.com.ar`** (no `frodosoft.com.ar` a secas).
- 🔴 **El remitente (`From:`) de cualquier mail que mandes por este relay TIENE que ser `@mail.frodosoft.com.ar`** (ej. `noreply@mail.frodosoft.com.ar`). Mailgun rechaza cualquier otro dominio de remitente porque es el único que está verificado con SPF/DKIM.
- Si tu app pone como remitente `algo@frodosoft.com.ar` (sin el `mail.`) o cualquier otro dominio, el envío va a fallar. Configuralo así desde el vamos, no lo dejes para debuggear después.

## Cómo conectarse desde una app — el detalle que importa

El relay publica el puerto en `127.0.0.1:2525` del **host** del VPS. Tus apps corren **dentro de contenedores Docker**, y `127.0.0.1`/`localhost` adentro de un contenedor es el propio contenedor, **no** el host — conectarse a `localhost:2525` desde el código de la app **no va a funcionar** (connection refused).

Hace falta el mecanismo estándar de Docker para que un contenedor le hable al host:

1. En el `docker-compose.yml` del servicio que manda el mail (el `server` de tu app), agregar:

   ```yaml
   services:
     server:
       # ...lo que ya tiene...
       extra_hosts:
         - "host.docker.internal:host-gateway"
   ```

2. En el código, usar `host.docker.internal` como host SMTP, **no** `localhost` ni `127.0.0.1`:

   ```js
   // ejemplo con nodemailer
   const transporter = nodemailer.createTransport({
     host: 'host.docker.internal',
     port: 2525,
     secure: false,        // el relay no pide TLS de tu app -- ya sale cifrado hacia Mailgun por su cuenta
     auth: undefined,      // el relay no pide autenticacion de la app -- esta restringido a 127.0.0.1 del host
     // from siempre @mail.frodosoft.com.ar, ver seccion de arriba
   })
   ```

No hace falta usuario/contraseña desde la app: el relay confía en cualquiera que le llegue por loopback del host (por eso está publicado únicamente en `127.0.0.1`, nunca en `0.0.0.0` — nadie de Internet puede llegar a él).

## Ventajas de este esquema (por qué está armado así)

- Las credenciales reales de Mailgun viven en **un solo lugar** (`/srv/docker/smtp-relay/secrets/mailgun_smtp_password.txt`, nunca en un repo), no repetidas/copiadas en el `.env` de cada app.
- El puerto del relay nunca se expone a Internet — solo accesible desde el propio VPS.
- Si en algún momento hay que rotar la contraseña de Mailgun, se cambia en un solo lugar, no en 3 apps.

## Estado (17/08/2026)

- [x] Dominio `mail.frodosoft.com.ar` verificado en Mailgun (registros DNS ya cargados en Cloudflare).
- [ ] Contenedor `smtp-relay` desplegado en el VPS.
- [ ] Facturacion-Web: implementar recuperación de contraseña (endpoint de solicitud + reset, campo de token en `User`, pantalla de frontend, mailer apuntando a este relay). Se hace en la sesión de Claude Code de ese repo — este documento es la referencia de "cómo mandar el mail", no reemplaza el trabajo de código ahí.
- [ ] Vet-Admin: mismo trabajo que Facturacion-Web (ya tiene auth real con `User.passwordHash`/JWT, le falta lo mismo: reset endpoints + frontend + mailer).
- [ ] Kinetic: **no aplica todavía** — hoy usa una sola contraseña compartida por consultorio (`APP_PASSWORD`, sin tabla de usuarios ni email de nadie guardado). Recuperación por mail no tiene sentido hasta decidir si se migra a usuarios reales (cambio de arquitectura más grande, se evalúa en la sesión de Kinetic). Mientras tanto, la "recuperación" sigue siendo manual: cambiar `APP_PASSWORD` en el `.env` del cliente y redesplegar.

## Deploy en el VPS

```bash
cd /srv/infra-notes && git pull origin main
mkdir -p /srv/docker/smtp-relay/secrets
cp vps/smtp-relay/docker-compose.yml /srv/docker/smtp-relay/docker-compose.yml
cp vps/smtp-relay/.gitignore /srv/docker/smtp-relay/.gitignore

nano /srv/docker/smtp-relay/secrets/mailgun_smtp_password.txt
# pegar SOLO la contraseña SMTP de Mailgun, sin espacios/saltos de linea extra
chmod 600 /srv/docker/smtp-relay/secrets/mailgun_smtp_password.txt

cd /srv/docker/smtp-relay
docker compose up -d
docker compose logs smtp-relay
```

### Probar el envío (desde el propio VPS, antes de integrar ninguna app)

```bash
apt-get install -y swaks 2>/dev/null || true   # si no esta instalado
swaks --to tu-email-personal@gmail.com \
      --from noreply@mail.frodosoft.com.ar \
      --server 127.0.0.1:2525 \
      --header "Subject: prueba relay" \
      --body "si llega esto, el relay funciona"
```

Si no querés instalar `swaks`, alcanza con revisar `docker compose logs smtp-relay` después de que alguna app le mande un mail real — debería verse la entrega o el rechazo con el motivo.

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- `CLAUDE.md` de cada app (`Facturacion-Web`, `Kinetic`, `Vet-Admin`) tiene un pointer a este documento.
