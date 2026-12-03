# SMTP Relay compartido (Mailgun) — para todas las apps del VPS

Documento de referencia único para **cualquier app alojada en este VPS** (Facturacion-Web/Frodosoft, Kinetic, Vet-Admin, Monitoreos, o una futura) que necesite mandar mail transaccional (recuperación de contraseña, notificaciones, etc.). Si estás en la sesión de Claude Code de una de esas apps y necesitás mandar un mail, **esto es lo que necesitás saber, no hace falta reinventar nada por app**.

> **Excepción: Pedidos Axion no usa este relay.** Sus mails tienen que salir de
> `rivaras-a@rivara.com.ar` (requisito del cliente) y este relay solo puede mandar desde
> `@mail.frodosoft.com.ar`, así que esa app habla directo con el SMTP de Microsoft 365 de esa
> casilla, autenticada. Es la única con un secreto en su `.env`. Tiene fecha de vencimiento:
> Microsoft apaga la autenticación básica de SMTP AUTH a fin de diciembre de 2026 — ver
> [`../proyectos/pedidosaxion.md`](../proyectos/pedidosaxion.md) sección 11. Si en algún momento
> se quiere unificar, el camino es dar de alta el dominio de Rivara en Mailgun.

## Qué es

Un contenedor Postfix (`boky/postfix`) corriendo en `/srv/docker/mail` que actúa de "smart host": recibe mail por SMTP simple desde cualquier proceso del VPS y lo reenvía autenticado hacia Mailgun. Así ninguna app necesita guardar las credenciales de Mailgun por separado — solo le habla al relay.

Compose versionado acá: [`mail/docker-compose.yml`](mail/docker-compose.yml).

## Dominio y remitente — LEER ANTES DE CODEAR

- Dominio verificado en Mailgun: **`mail.frodosoft.com.ar`** (no `frodosoft.com.ar` a secas).
- 🔴 **El remitente (`From:`) de cualquier mail que mandes por este relay TIENE que ser `@mail.frodosoft.com.ar`** (ej. `noreply@mail.frodosoft.com.ar`). Mailgun rechaza cualquier otro dominio de remitente porque es el único que está verificado con SPF/DKIM.
- Si tu app pone como remitente `algo@frodosoft.com.ar` (sin el `mail.`) o cualquier otro dominio, el envío va a fallar. Configuralo así desde el vamos, no lo dejes para debuggear después.

## Cómo conectarse desde una app — el detalle que importa

> ⚠️ **Corregido el 19/08.** Este documento decía antes que había que usar `extra_hosts: ["host.docker.internal:host-gateway"]` y conectarse a `host.docker.internal:2525`. **Eso no funciona**, y se comprobó en producción con Facturacion-Web (`Connection timeout` en los logs). Motivo: el puerto `2525` está publicado **solo en `127.0.0.1` del host**, mientras que `host.docker.internal` resuelve a la IP del bridge de Docker (ej. `172.17.0.1`), donde ese puerto **no escucha** — y encima UFW bloquea el tráfico entrante por el bridge. El mecanismo correcto es una **red Docker compartida**, descrito abajo.

Las apps le hablan al relay **contenedor a contenedor**, por una red Docker compartida llamada `mail_net`. Así el tráfico nunca pasa por el host ni por el firewall.

1. Crear la red una sola vez en el VPS (si todavía no existe):

   ```bash
   docker network create mail_net
   ```

2. En el `docker-compose.yml` del servicio que manda el mail (el `server` de tu app), sumarlo a esa red:

   ```yaml
   services:
     server:
       # ...lo que ya tiene...
       networks:
         - net          # la red interna propia de la app (no se toca)
         - mail_net     # + la compartida con el relay

   networks:
     net:
       driver: bridge
     mail_net:
       external: true   # la crea el operador, no este compose
   ```

3. En el código, el host SMTP es **`mail`** (el `container_name` del relay) y el puerto es **`25`** (el puerto interno del contenedor, **no** el `2525` publicado en el host):

   ```js
   // ejemplo con nodemailer
   const transporter = nodemailer.createTransport({
     host: 'mail',
     port: 25,
     secure: false,        // el relay no pide TLS de tu app -- ya sale cifrado hacia Mailgun por su cuenta
     auth: undefined,      // el relay no pide autenticacion -- solo es alcanzable desde mail_net
     tls: { rejectUnauthorized: false },   // OBLIGATORIO, ver abajo
     // from siempre @mail.frodosoft.com.ar, ver seccion de arriba
   })
   ```

   ⚠️ **`tls: { rejectUnauthorized: false }` no es opcional.** El relay anuncia STARTTLS con un **certificado autofirmado**, así que nodemailer cifra el salto pero después falla al validarlo (`self-signed certificate`) y corta la conexión — el mail nunca sale. Le pasó a Facturacion-Web el 19/08 y costó un par de rondas de diagnóstico, porque el error aparece recién al enviar, no al configurar.

   Es seguro **únicamente porque este salto es contenedor-a-contenedor dentro de la red privada `mail_net`** y nunca sale del host: no hay dónde interceptarlo. El tramo que sí viaja por Internet (del relay a Mailgun) lo cifra y **valida** Postfix aparte, con `smtp_tls_security_level=encrypt`. Esta excepción aplica solo al relay del sistema: si una app manda mail por un SMTP propio (ej. la cuenta de Gmail de un cliente), ahí la validación se mantiene estricta.

No hace falta usuario/contraseña desde la app: el relay solo es alcanzable desde `mail_net` (y desde el loopback del host, para pruebas manuales), nunca desde Internet.

**El `127.0.0.1:2525` publicado sigue existiendo**, pero es únicamente para probar a mano desde el propio VPS (ver la sección de `swaks` más abajo). Ninguna app lo usa.

## Ventajas de este esquema (por qué está armado así)

- Las credenciales reales de Mailgun viven en **un solo lugar** (`/srv/docker/mail/secrets/mailgun_smtp_password.txt`, nunca en un repo), no repetidas/copiadas en el `.env` de cada app.
- El puerto del relay nunca se expone a Internet — solo accesible desde el propio VPS.
- Si en algún momento hay que rotar la contraseña de Mailgun, se cambia en un solo lugar, no en 3 apps.

## Estado (actualizado 16/09/2026)

- [x] Dominio `mail.frodosoft.com.ar` verificado en Mailgun (registros DNS ya cargados en Cloudflare).
- [x] Contenedor `mail` desplegado en el VPS y **probado con envío real** (confirmado por el usuario el 19/08).
- [x] Facturacion-Web: **hecho** (fecha sin confirmar acá). Es el modelo del que se calcó Vet-Admin el 13/09 — mismo diseño de recuperación, misma administración de usuarios y el mismo mailer con el logo inline por `cid:`.
- [x] Vet-Admin: **hecho el 13/09**, calcado de Facturacion-Web. `POST /api/auth/forgot-password` manda el link y `POST /api/auth/reset-password` lo consume; las dos rutas van **antes** de `requireAuth`, justamente porque se usan cuando no se puede iniciar sesión. Cuatro detalles que conviene replicar:
  - En la base queda **solo el sha256 del token** (`User.resetTokenHash`), no el token: ni con la base en la mano se puede fabricar un link. Vive 1 hora y es de un solo uso.
  - `forgot-password` responde 200 exista o no el email, para no filtrar qué direcciones están registradas.
  - El link llega como `?reset=<token>` **antes del hash** (`https://host/?reset=…#/`) porque el front usa HashRouter. Si la app usa HashRouter, un `#/reset?token=…` no le llega al servidor ni lo lee `window.location.search`.
  - ⚠️ El usuario del seed (`admin@vetadmin.local`) no es un buzón real: a esa cuenta el link **no le llega**. Conviene que al menos un usuario tenga un mail de verdad antes de necesitar la recuperación.
- [x] Monitoreos: **hecho**. Lo usa para el recordatorio semanal de lotes sin monitorear, no para recuperación de contraseña (ahí un admin restablece la contraseña a mano desde la propia app). Sin `SMTP_*` la app funciona igual y el aviso queda solo dentro de la aplicación — ver [`../proyectos/monitoreos.md`](../proyectos/monitoreos.md) sección 10.
- [x] Kinetic: **hecho el 23/08**. Se migró de la contraseña única por consultorio (`APP_PASSWORD`) a usuarios reales (tabla `User` con bcrypt + JWT en cookie httpOnly), y se implementó la recuperación por mail contra este relay. Detalle en [`../proyectos/kinetic.md`](../proyectos/kinetic.md) sección 8b. Dos cosas a tener en cuenta al replicar:
  - El `server` de **cada cliente** tiene que estar en la red `mail_net` (Kinetic tiene un `docker-compose.yml` por consultorio, no uno solo).
  - Al desplegar no existe ningún usuario todavía: hay que crear el primero a mano con `docker compose exec server node server/scripts/createUser.js ...`, si no nadie puede entrar ni pedir recuperación.

## Checklist sugerida para implementar "recuperación de contraseña" en cada app

Esto es una guía de forma, no una instrucción rígida — cada sesión de app la adapta a su propio schema/stack. Las cuatro apps ya la tienen resuelta; queda como referencia para la próxima app que se sume, y para no diverger innecesariamente en el diseño:

1. **Campos en `User`** (Prisma): `resetToken` (string, nullable) + `resetTokenExpiresAt` (datetime, nullable). No reusar el JWT de sesión como token de reset — son propósitos distintos (uno autentica, el otro autoriza un cambio de contraseña puntual).
2. **`POST /api/auth/forgot-password`** (body: `email`): busca el `User`, si existe genera un token random (ej. `crypto.randomBytes(32).toString('hex')`), lo guarda con expiración corta (30–60 min), y manda el mail con un link tipo `https://<subdominio-de-la-app>/reset-password?token=...`. **Responder siempre 200 aunque el email no exista** (no revelar si un email está registrado — evita enumeración de usuarios).
3. **`POST /api/auth/reset-password`** (body: `token`, `newPassword`): busca `User` por `resetToken`, valida que no esté expirado, hashea la nueva password (`bcrypt`), la guarda, y **limpia** `resetToken`/`resetTokenExpiresAt` (un token es de un solo uso).
4. **Mailer** (`nodemailer` + este relay, ver secciones de arriba): un módulo chico (ej. `server/src/mailer.js`) con una función `sendPasswordResetEmail(to, resetUrl)` — mantiene el `From:`/host/puerto en un solo lugar del código de la app.
5. **Frontend**: pantalla "Olvidé mi contraseña" (pide email, llama a `forgot-password`) + pantalla "Restablecer contraseña" (lee `token` de la URL, pide password nueva, llama a `reset-password`).
6. **`docker-compose.yml`** de cada empresa/instancia: sumar el servicio `server` a la red `mail_net` (ver sección "Cómo conectarse desde una app" más arriba) — sin esto el mailer no llega al relay. **No** usar `extra_hosts`/`host.docker.internal`: no funciona, ver la advertencia de esa sección.

No hace falta que las tres apps usen exactamente el mismo nombre de endpoint/campo — la parte que **sí** tiene que ser idéntica entre apps es cómo se conectan al relay (dominio remitente, host, puerto), documentada arriba.

## Deploy en el VPS

```bash
cd /srv/infra-notes && git pull origin main
docker network create mail_net       # una sola vez; si ya existe, avisa y no pasa nada
mkdir -p /srv/docker/mail/secrets
cp vps/mail/docker-compose.yml /srv/docker/mail/docker-compose.yml
cp vps/mail/.gitignore /srv/docker/mail/.gitignore

nano /srv/docker/mail/secrets/mailgun_smtp_password.txt
# pegar SOLO la contraseña SMTP de Mailgun, sin espacios/saltos de linea extra
chmod 600 /srv/docker/mail/secrets/mailgun_smtp_password.txt

cd /srv/docker/mail
docker compose up -d
docker compose logs mail
```

Confirmar que el relay quedó en la red compartida:

```bash
docker network inspect mail_net --format '{{range .Containers}}{{.Name}} {{end}}'
# tiene que listar al menos "mail" (y los "server" de cada app, una vez redesplegadas)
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

Si no querés instalar `swaks`, alcanza con revisar `docker compose logs mail` después de que alguna app le mande un mail real — debería verse la entrega o el rechazo con el motivo.

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- `CLAUDE.md` de cada app (`Facturacion-Web`, `Kinetic`, `Vet-Admin`) tiene un pointer a este documento.
