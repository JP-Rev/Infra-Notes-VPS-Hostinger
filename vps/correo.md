# Servidor de correo propio (poste.io)

Buzones reales en el VPS para `contacto@`, `jpreale@` y `soporte@frodosoft.com.ar`, con webmail. Decidido el 21/10/2026.

**Estado: planificado, sin desplegar.** Hay verificaciones previas que lo condicionan — ver sección 1.

> Esto es **distinto** del relay de [`mail.md`](mail.md). El relay solo **envía**, lo usan las apps, y seguirá existiendo igual. Esto suma la capacidad de **recibir** y de tener buzones.

## 0. Por qué propio y no un servicio

A tres buzones, las alternativas eran Zoho Mail (gratis hasta 5 buzones, también solo webmail), Zoho Mail Lite (~USD 3/mes, con IMAP) o Google Workspace (~USD 21/mes). Se eligió autohospedar por costo y control.

Vale dejar registrado el intercambio real: se ahorra la cuota, y se asume el mantenimiento — parches, antispam, vigilar entregabilidad y que los buzones entren en los backups. **Si algún día el mantenimiento pesa más que los USD 3, Zoho da exactamente este mismo alcance sin nada de eso.**

## 1. 🔴 Verificar ANTES de desplegar

| Qué | Cómo | Resultado |
|---|---|---|
| Puerto 25 saliente | `timeout 5 bash -c 'exec 3<>/dev/tcp/gmail-smtp-in.l.google.com/25 && head -1 <&3'` | ✅ Abierto (21/10): `220 mx.google.com ESMTP` |
| IP en blocklist.de | `curl -s "https://api.blocklist.de/api.php?ip=179.198.127.11"` | ✅ Limpia: 0 reportes |
| **IP en Spamhaus** | `dig +short 11.127.198.179.zen.spamhaus.org` | ⬜ **Pendiente** |
| **PTR de la IP** | `dig +short -x 179.198.127.11` | ⬜ **Pendiente** |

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

**El PTR** seguramente devuelva `srv1901284.hstgr.cloud`, el hostname genérico de Hostinger. Funciona, pero un PTR genérico suma puntos de spam. Cambiarlo desde el panel de Hostinger a `mx.frodosoft.com.ar`.

## 2. Dos nombres, no uno

Este es el punto de diseño que más confunde:

| Nombre | Nube | Para qué |
|---|---|---|
| `correo.frodosoft.com.ar` | 🟠 **Proxied** | Webmail y panel, por Nginx |
| `mx.frodosoft.com.ar` | ⚫ **DNS only** | Destino del MX, HELO y PTR |

🔴 **El MX no puede apuntar a un nombre proxied.** Un nombre con nube naranja resuelve a IPs de Cloudflare, y Cloudflare no habla SMTP: el correo entrante se perdería. El MX tiene que resolver directo al VPS.

No se usa `mail.frodosoft.com.ar` porque ese nombre ya lo tiene Mailgun para el relay.

## 3. Registros de DNS

```
correo    A      179.198.127.11      Proxied
mx        A      179.198.127.11      DNS only
@         MX     mx.frodosoft.com.ar   (prioridad 10)
```

⚠️ **El MX del apex es excluyente con Cloudflare Email Routing.** O recibís vos, o recibe Cloudflare y reenvía. No las dos.

Y los registros de autenticación, que son los que deciden si tu correo llega o va a spam:

```
@        TXT   "v=spf1 a:mx.frodosoft.com.ar include:mailgun.org ~all"
_dmarc   TXT   "v=DMARC1; p=none; rua=mailto:contacto@frodosoft.com.ar"
```

El DKIM lo genera poste.io al dar de alta el dominio; se copia de su panel a Cloudflare.

🔴 **Solo puede existir UN registro SPF por dominio.** Si ya hubiera otro en el apex, hay que **fusionarlos en uno**, no agregar un segundo: dos registros SPF se invalidan entre sí y el correo empieza a caer en spam. El `include:mailgun.org` está porque el relay sigue enviando desde el mismo dominio.

`p=none` en DMARC solo observa, no rechaza. Es el modo correcto para empezar; se endurece a `quarantine` recién con semanas de informes limpios.

## 4. Despliegue

Compose: [`correo/docker-compose.yml`](correo/docker-compose.yml). Sitio de Nginx: [`../nginx/correo-frodosoft.conf`](../nginx/correo-frodosoft.conf).

```bash
# 1. Que nada este escuchando ya en el 25
ss -tlnp | grep ':25 ' && echo "OCUPADO, resolver antes" || echo "libre"

# 2. Storage (bajo /srv/storage para que entre en los backups)
mkdir -p /srv/storage/correo

# 3. Levantar
cd /srv/infra-notes && git pull origin main
mkdir -p /srv/docker/correo
cp vps/correo/docker-compose.yml /srv/docker/correo/
cd /srv/docker/correo && docker compose up -d
docker compose logs -f          # la primera arrancada tarda, inicializa todo

# 4. Abrir el 25 en el firewall
ufw allow 25/tcp
ufw status numbered

# 5. Nginx para el webmail
cd /srv/infra-notes
cp nginx/correo-frodosoft.conf /etc/nginx/sites-available/correo-frodosoft
ln -s /etc/nginx/sites-available/correo-frodosoft /etc/nginx/sites-enabled/correo-frodosoft
nginx -t && systemctl reload nginx
```

Después, en `https://correo.frodosoft.com.ar`: crear el administrador, dar de alta el dominio `frodosoft.com.ar`, copiar el DKIM que genera a Cloudflare, y crear los tres buzones.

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
