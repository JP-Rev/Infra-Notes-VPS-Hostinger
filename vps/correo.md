# Servidor de correo propio (poste.io)

Buzones reales en el VPS para `contacto@`, `jpreale@` y `soporte@frodosoft.com.ar`, con webmail. Decidido el 21/10/2026.

**Estado: sin desplegar, pero habilitado.** Las verificaciones previas se corrieron el 21/10 y salieron bien — ver sección 1.

> Esto es **distinto** del relay de [`mail.md`](mail.md). El relay solo **envía**, lo usan las apps, y seguirá existiendo igual. Esto suma la capacidad de **recibir** y de tener buzones.

## 0. Por qué propio y no un servicio

A tres buzones, las alternativas eran Zoho Mail (gratis hasta 5 buzones, también solo webmail), Zoho Mail Lite (~USD 3/mes, con IMAP) o Google Workspace (~USD 21/mes). Se eligió autohospedar por costo y control.

Vale dejar registrado el intercambio real: se ahorra la cuota, y se asume el mantenimiento — parches, antispam, vigilar entregabilidad y que los buzones entren en los backups. **Si algún día el mantenimiento pesa más que los USD 3, Zoho da exactamente este mismo alcance sin nada de eso.**

## 1. 🔴 Verificar ANTES de desplegar

| Qué | Cómo | Resultado |
|---|---|---|
| Puerto 25 saliente | `timeout 5 bash -c 'exec 3<>/dev/tcp/gmail-smtp-in.l.google.com/25 && head -1 <&3'` | ✅ Abierto (21/10): `220 mx.google.com ESMTP` |
| IP en blocklist.de | `curl -s "https://api.blocklist.de/api.php?ip=179.198.127.11"` | ✅ Limpia: 0 reportes |
| IP en Spamhaus ZEN | `dig +short 11.127.198.179.zen.spamhaus.org` | ✅ Vacío = **no listado** (21/10). Ni siquiera en PBL, que es lo habitual en un VPS |
| Control de la consulta | `dig +short 2.0.0.127.zen.spamhaus.org` | ✅ `127.0.0.2` `.4` `.10` (21/10) — el camino funciona, el vacío de arriba vale |
| SPF previo en el apex | `dig +short TXT frodosoft.com.ar \| grep -i spf` | ✅ No hay ninguno (21/10): el nuestro entra sin fusionar |
| PTR de la IP | `dig +short -x 179.198.127.11` | ⚠️ `srv1901284.hstgr.cloud` — genérico, conviene cambiarlo pero no bloquea (ver abajo) |
| RAM disponible | `free -h` | ✅ 6,4 GB libres de 7,8 GB (21/10) — alcanza para ClamAV, se despliega completo |
| Puertos 25 y 8084 | `ss -tlnp \| grep ':25 '` | ✅ Los dos libres (21/10) |

Al 21/10 el VPS resolvía por `153.92.2.6` (el de Hostinger), con `1.1.1.1` y `8.8.4.4` como respaldo. Importa: si la consulta hubiera salido por uno de esos dos, Spamhaus habría devuelto `127.255.255.254` y el resultado no valdría.

**Spamhaus es la que deciden Gmail y Outlook**, no blocklist.de. Las dos consultas van **desde el VPS**: no sirve hacerlas desde otra máquina, y menos por un resolver público — ver la última fila de la tabla de abajo. Si falta `dig`: `apt-get install -y dnsutils`.

```bash
# Con que resolver pregunta el VPS (importa para Spamhaus)
resolvectl status | grep -i 'dns server' || cat /etc/resolv.conf

dig +short     11.127.198.179.zen.spamhaus.org   # vacio = no listado
dig +short TXT 11.127.198.179.zen.spamhaus.org   # el motivo, si esta listado
dig +short -x  179.198.127.11                    # PTR actual
```

Cómo leer la respuesta de ZEN (la IP va al revés en la consulta: `11.127.198.179`):

| Respuesta | Lista | Qué significa | Qué hacer |
|---|---|---|---|
| *(vacío)* | — | No listado | Seguir con el despliegue |
| `127.0.0.2` `.3` | SBL / CSS | La IP tiene historial de spam | 🔴 No desplegar envío directo; Mailgun como smarthost y pedir baja |
| `127.0.0.4`–`.7` | XBL | Máquina comprometida o proxy abierto | 🔴 Revisar el VPS antes que el correo |
| `127.0.0.10` `.11` | **PBL** | "Este rango no debería enviar correo directo" | ⚠️ Muy común en VPS. **No bloquea el plan**: se envía por el smarthost de Mailgun (sección 5), que era la recomendación igual |
| `127.255.255.252` `.254` `.255` | — | La consulta se hizo por un resolver público (8.8.8.8, 1.1.1.1) o sin permiso | El resultado **no vale**; repetir con el resolver del proveedor |

El caso realista es PBL, y ya está contemplado: recibir es directo, enviar es por Mailgun. Lo que sí frena todo es SBL o XBL.

🔎 **Un "vacío" hay que validarlo.** Significa igual "no listado" que "la consulta nunca llegó", y es la respuesta que habilita todo el despliegue. Spamhaus mantiene una entrada de prueba, `127.0.0.2`, listada siempre a propósito:

```bash
dig +short 2.0.0.127.zen.spamhaus.org     # TIENE que devolver 127.0.0.x
```

Si eso devuelve vacío, el camino de consulta no funciona y el "no listado" de la IP real no prueba nada.

**El PTR** devuelve `srv1901284.hstgr.cloud`, el hostname genérico de Hostinger. Se cambia desde el panel de Hostinger (*VPS → Configuración → DNS inverso*) a `mx.frodosoft.com.ar`.

Vale aclarar cuánto importa, porque es menos de lo que parece: **el PTR se mira cuando TU servidor se conecta al de otro para entregar**. Con el smarthost de Mailgun (sección 5) esa conexión la hace Mailgun, con su IP y su PTR — el tuyo no participa. Conviene corregirlo igual, porque es gratis y porque queda bien si algún día se envía directo, pero **no es un bloqueante**: no afecta en nada al correo entrante.

## 2. Dos nombres, no uno

Este es el punto de diseño que más confunde:

| Nombre | Nube | Para qué |
|---|---|---|
| `correo.frodosoft.com.ar` | 🟠 **Proxied** | Webmail y panel, por Nginx |
| `mx.frodosoft.com.ar` | ⚫ **DNS only** | Destino del MX, HELO y PTR |

🔴 **El MX no puede apuntar a un nombre proxied.** Un nombre con nube naranja resuelve a IPs de Cloudflare, y Cloudflare no habla SMTP: el correo entrante se perdería. El MX tiene que resolver directo al VPS.

No se usa `mail.frodosoft.com.ar` porque ese nombre ya lo tiene Mailgun para el relay.

## 3. Registros de DNS

**Antes de levantar nada** — los dos `A`:

```
correo    A      179.198.127.11      Proxied     (nube naranja)
mx        A      179.198.127.11      DNS only    (nube gris)
```

**Recién al final**, cuando los buzones ya existen:

```
@         MX     mx.frodosoft.com.ar   (prioridad 10)
@         TXT    "v=spf1 a:mx.frodosoft.com.ar include:mailgun.org ~all"
_dmarc    TXT    "v=DMARC1; p=none; rua=mailto:contacto@frodosoft.com.ar"
```

🔴 **El MX va último, no primero.** Es el registro que le dice al mundo "mandame correo acá". Puesto antes de que existan los buzones, poste.io rechaza cada mensaje con `550 user unknown` y **el remitente recibe un rebote**: correo perdido de verdad, no demorado. Hoy el apex no tiene MX, así que no hay apuro — el correo a `@frodosoft.com.ar` ya rebota igual.

⚠️ **El MX del apex es excluyente con Cloudflare Email Routing.** O recibís vos, o recibe Cloudflare y reenvía. No las dos.

El DKIM lo genera poste.io al dar de alta el dominio; se copia de su panel a Cloudflare.

🔴 **Solo puede existir UN registro SPF por dominio.** Antes de agregarlo hay que mirar si ya existe uno en el apex:

```bash
dig +short TXT frodosoft.com.ar | grep spf
```

Si aparece otro, hay que **fusionarlos en uno**, no agregar un segundo: dos registros SPF se invalidan entre sí y el correo empieza a caer en spam. El `include:mailgun.org` está porque el relay sigue enviando desde el mismo dominio.

⚠️ Y dice `a:mx.frodosoft.com.ar`, **no `a` a secas**, a propósito. `a` pelado significa "las IP del `A` del apex", y el apex va proxied: eso autorizaría a *todo Cloudflare* a enviar en nombre del dominio — decenas de miles de servidores ajenos. El SPF tiene que nombrar el host que realmente envía.

`p=none` en DMARC solo observa, no rechaza. Es el modo correcto para empezar; se endurece a `quarantine` recién con semanas de informes limpios.

## 4. Despliegue

Compose: [`correo/docker-compose.yml`](correo/docker-compose.yml). Sitio de Nginx: [`../nginx/correo-frodosoft.conf`](../nginx/correo-frodosoft.conf).

El orden importa: **el MX se agrega al final** (ver sección 3), y el sitio de Nginx va *después* de que el contenedor responda, porque si no el `default_server` con `return 444` se come las consultas y el navegador muestra un 520 confuso (pasó el 11/09 con los subdominios admin).

**Paso 0 — DNS en Cloudflare.** Crear solo los dos registros `A`: `correo` **Proxied** y `mx` **DNS only**. Sin MX todavía.

### ⚠️ La RAM es la restricción real

poste.io no es un contenedor: son Postfix, Dovecot, Rspamd, **ClamAV**, Nginx, PHP y Roundcube adentro de uno. ClamAV carga las firmas de virus en memoria y pide **~1 GB para él solo**; poste.io documenta 2 GB como mínimo del sistema.

En este VPS ya corren ~19 contenedores, así que hay que medir antes:

```bash
free -h
```

Si el `available` queda por debajo de ~1,5 GB, el modo de falla es desagradable: el OOM killer mata a `clamd`, poste.io lo reinicia, y el contenedor entra en un ciclo que *parece* funcionar pero entrega el correo con demoras enormes o lo descarta. **No avisa.**

Si la RAM está justa, se desactiva el antivirus desde el panel (*System settings → Antivirus → off*) y queda Rspamd como único filtro, que es liviano y hace el 90% del trabajo. Con el smarthost de Mailgun el correo saliente ya pasa por los filtros de Mailgun, así que lo que se pierde es solo el escaneo de adjuntos entrantes.

**Paso 1 — Verificar y levantar:**

```bash
# El 25 tiene que estar libre. El relay de mail.md NO molesta: publica en
# 127.0.0.1:2525, no en el 25. Si aparece algo aca, es un Postfix del host.
ss -tlnp | grep ':25 ' && echo "OCUPADO, resolver antes" || echo "libre"
ss -tlnp | grep ':8084 ' && echo "8084 OCUPADO" || echo "8084 libre"

# Storage (bajo /srv/storage para que entre en los backups)
mkdir -p /srv/storage/correo

cd /srv/infra-notes && git pull origin main
mkdir -p /srv/docker/correo
cp vps/correo/docker-compose.yml /srv/docker/correo/
cd /srv/docker/correo && docker compose up -d
docker compose logs -f          # la primera arrancada tarda, inicializa todo
```

**Paso 2 — Confirmar que responde antes de tocar Nginx:**

```bash
curl -s -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8084/    # 200 o 30x
```

**Paso 3 — Firewall y Nginx:**

⚠️ La regla de UFW es **documentación, no protección**: Docker publica el `25` escribiendo sus propias reglas de iptables, que no pasan por las cadenas de UFW. O sea que el puerto queda abierto apenas levanta el contenedor, con o sin `ufw allow`. Se agrega igual para que `ufw status` refleje la realidad y nadie concluya más adelante que el 25 está cerrado. Ver [`servidor-base.md`](servidor-base.md) sección 6.

```bash
ufw allow 25/tcp
ufw status numbered

cd /srv/infra-notes
cp nginx/correo-frodosoft.conf /etc/nginx/sites-available/correo-frodosoft
ln -s /etc/nginx/sites-available/correo-frodosoft /etc/nginx/sites-enabled/correo-frodosoft
nginx -t && systemctl reload nginx
```

**Paso 4 — Panel.** En `https://correo.frodosoft.com.ar`: crear el administrador, dar de alta el dominio `frodosoft.com.ar`, crear los tres buzones y configurar el smarthost (sección 5).

**Paso 5 — DKIM, SPF, DMARC y MX**, en ese orden, con los valores de la sección 3. El MX último.

**Paso 6 — Probar**, antes de publicar la dirección en la landing:

```bash
# Que el MX resuelva a la IP del VPS y NO a Cloudflare
dig +short MX frodosoft.com.ar
dig +short mx.frodosoft.com.ar          # tiene que dar 179.198.127.11

# Que NO sea open relay: desde afuera del VPS, un envio de un dominio
# ajeno a otro dominio ajeno tiene que ser RECHAZADO.
```

Y mandarse un correo real desde Gmail a `contacto@frodosoft.com.ar`, revisar que llegue, responder, y mirar en el Gmail de destino que el encabezado diga `SPF: PASS` y `DKIM: PASS` (*Mostrar original*).

## 5. Envío: smarthost por Mailgun (recomendado)

Aunque el puerto 25 saliente esté abierto, **conviene que el correo salga por Mailgun igual**. Tu IP no tiene historial de envío; la de Mailgun sí. Es la diferencia entre llegar a la bandeja de entrada y llegar a spam.

En el panel de poste.io, *Settings → SMTP relay*: host `smtp.mailgun.org`, puerto `587`, y las credenciales del dominio verificado.

Recibís vos, enviás por Mailgun. Lo mejor de los dos.

## 6. Solo webmail: por qué, y qué implicaría cambiarlo

Este despliegue **no publica** los puertos 110, 143, 993, 465 ni 587. Se entra por el navegador, nada más.

El motivo no es simplificar porque sí: **el certificado Origin de Cloudflare solo lo valida Cloudflare**. Sirve para el webmail, porque ahí Cloudflare termina el HTTPS del navegador y Nginx hace el resto. Pero un cliente de correo (Gmail en el celular, Thunderbird, Outlook) habla **directo** con el VPS, sin Cloudflare en el medio, y rechazaría ese certificado.

Para habilitar clientes de correo haría falta:

1. Un certificado **públicamente válido** para `mx.frodosoft.com.ar`. poste.io lo sacaría solo de Let's Encrypt, pero necesita el puerto 80, que lo tiene Nginx. Hay que emitirlo aparte con **certbot por desafío DNS-01** contra la API de Cloudflare.
2. Copiarlo al `/data/ssl/` de poste.io y automatizar la renovación cada 90 días.
3. Publicar 993 y 465, y abrirlos en UFW.

O sea que reintroduce el ciclo de renovación de Let's Encrypt que el certificado Origin había evitado — con el modo de falla clásico: vence de madrugada y el correo deja de funcionar. Si se hace, el vencimiento tiene que estar monitoreado.

## 7. Backups

Los buzones viven en `/srv/storage/correo/`, así que **entran solos** en el backup diario (ver [`backups.md`](backups.md)): el sync de archivos se lleva los mensajes, y cualquier base que poste.io deje ahí la toma el script de bases.

⚠️ A diferencia de las apps, acá **los datos no se pueden regenerar**: un correo perdido no se vuelve a crear desde el código. Es el servicio donde el backup más importa.

Conviene verificar después de la primera semana que el storage de correo efectivamente aparece:

```bash
/srv/scripts/backup-listar.sh storage correo
```

## 8. Lo que estás asumiendo al autohospedar

Para que esté por escrito y no sea una sorpresa dentro de seis meses:

- **Entregabilidad.** Si tu IP se ensucia, tu correo empieza a caer en spam y te enterás tarde. El smarthost de Mailgun mitiga esto casi por completo.
- **Parches.** poste.io es un contenedor con Postfix, Dovecot y un panel web, expuesto a Internet en el 25. Hay que actualizarlo: `docker compose pull && docker compose up -d`. ⚠️ Con `:latest`, el contenedor **no se actualiza solo** — ver la advertencia en [`servidor-base.md`](servidor-base.md).
- **Es un blanco.** Un servidor de correo abierto mal configurado se convierte en relay de spam en horas. poste.io viene cerrado por defecto, pero conviene confirmar que no sea open relay después de desplegar.
- **Falla en silencio.** Nadie te avisa que dejaste de recibir. Vale mandarse un mail de prueba cada tanto.

## Ver también

- [`mail.md`](mail.md) — el relay de salida que ya usan las cuatro apps. Sigue igual.
- [`seguridad.md`](seguridad.md) — el certificado Origin y por qué no sirve para IMAP.
- [`backups.md`](backups.md) — el esquema que cubre los buzones.
