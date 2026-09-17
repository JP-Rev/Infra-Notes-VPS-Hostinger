# Evolution API — WhatsApp compartido del VPS

Pasarela de WhatsApp para todos los proyectos del VPS. Mantiene abierta una
sesión de WhatsApp (vinculada escaneando un QR) y expone una API HTTP; las apps
no hablan con WhatsApp, le pegan a este servicio.

Mismo criterio que el relay de mail: servicio propio, publicado **sólo en
loopback**, y una red Docker compartida para que lo alcancen las apps.

A diferencia de Portainer / File Browser / CloudBeaver, **no se expone por
subdominio**: no tiene interfaz que haga falta abrir desde afuera. El puerto
publicado se usa nada más que para dar de alta instancias y escanear el QR, por
túnel SSH. Las apps entran por la red interna.

⚠️ **Puerto 8081.** Es el mismo que usaba el esquema viejo de herramientas admin
por HTTP plano, retirado el 11/09 (ver [`servidor-base.md`](servidor-base.md)
sección 5). Quedó libre en ese momento; si leés notas anteriores a esa fecha va
a figurar como ocupado. **No se elige el 8080 porque ese lo tiene File
Browser** — ese choque ya nos pasó: el `curl` del alta de instancia devolvía el
HTML de File Browser en vez del JSON de Evolution.

✅ **Operativo desde el 16/09/2026.** Instancia `vetadmin` vinculada y envío
real confirmado. Corre desde `/srv/infra-notes/vps/evolution`.

- Compose: [`evolution/docker-compose.yml`](evolution/docker-compose.yml)
- Variables: [`evolution/.env.example`](evolution/.env.example)
- Proyecto: <https://github.com/evolution-foundation/evolution-api>

> **El número remitente es el del teléfono vinculado a la instancia.** No es
> algo que la app mande en cada pedido: para cambiarlo hay que vincular otro
> WhatsApp escaneando un QR nuevo.

---

## 1. Generar las claves

🔴 **Generalas primero y pegá el resultado en el `.env`.** Un `.env` de Docker
Compose **no es un script**: `$(openssl rand -hex 32)` no se ejecuta, se guarda
como texto literal y esa termina siendo la apikey.

```bash
openssl rand -hex 32      # AUTHENTICATION_API_KEY
openssl rand -hex 24      # POSTGRES_PASSWORD
```

Cada uno imprime una línea de hexadecimal. Copiá esa salida.
`-hex 32` son 32 bytes al azar en hexadecimal, o sea 64 caracteres.

## 2. Levantar el stack

La red es externa y se crea **una sola vez**; no la crea ningún compose porque
la comparten todas las apps:

```bash
docker network create evolution_net
```

Si te la salteás, `docker compose up` baja las imágenes y recién ahí falla con
`network evolution_net declared as external, but could not be found`. No se
rompió nada: creá la red y volvé a levantar.

```bash
cd /srv/infra-notes/vps/evolution        # ver sección 8 de servidor-base.md
cp .env.example .env                      # completar las dos claves
docker compose up -d
docker compose logs -f evolution
```

Para llegar al puerto desde tu máquina, túnel SSH (UFW sólo deja pasar 22/80/443):

```bash
ssh -L 8081:127.0.0.1:8081 root@179.198.127.11
```

⚠️ La password de Postgres va en **dos lugares** del `.env`: dentro de
`DATABASE_CONNECTION_URI` y en `POSTGRES_PASSWORD`. Tienen que coincidir.

**Confirmá que del otro lado está Evolution y no otra cosa** antes de seguir:

```bash
API=http://127.0.0.1:8081
curl -s $API | head -5
```

Tiene que devolver JSON. Si devuelve HTML, ese puerto lo tiene otro servicio
—nos pasó con File Browser en el 8080— y hay que elegir otro:

```bash
docker compose ps
docker compose logs evolution
ss -tlnp | grep 8081
```

🔴 **Mirá que `evolution` figure en `docker compose ps`, no sólo `evolution_db`
y `evolution_redis`.** En el primer intento quedaron corriendo la base y Redis
mientras el contenedor de Evolution nunca arrancó: los dos primeros no dependen
de nada y levantan igual, así que `docker ps` se veía poblado y el único
servicio que importaba estaba caído. El síntoma era que el puerto no respondía
nada.

Cuando arranca bien, el log termina así:

```
[Evolution API]  v2.3.7  INFO  [WA MODULE]         Module - ON
[Evolution API]  v2.3.7  INFO  [PrismaRepository]  Repository:Prisma - ON
```

## 3. Crear una instancia y vincular el teléfono

Una instancia = una sesión de WhatsApp = un número. Se puede tener más de una
(por ejemplo, un número por proyecto).

La apikey es la que generaste en el paso 1; leela del `.env` en vez de
copiarla a mano:

```bash
cd /srv/infra-notes/vps/evolution
API=http://127.0.0.1:8081
KEY=$(grep '^AUTHENTICATION_API_KEY=' .env | cut -d= -f2-)
echo $KEY      # tiene que imprimir el hexadecimal, no vacío
```

⚠️ No escribas `KEY=<tu clave>` con los signos `<>`: bash los toma como
redirección, tira `syntax error near unexpected token` y deja la variable vacía.

```bash
# crear la instancia (elegí un nombre por proyecto, ej. "vetadmin")
curl -X POST $API/instance/create \
  -H "apikey: $KEY" -H 'Content-Type: application/json' \
  -d '{"instanceName":"vetadmin","integration":"WHATSAPP-BAILEYS","qrcode":true}'

# el QR, dibujado en la terminal: mas comodo que bajarse un PNG por SSH
apt install -y qrencode
curl -s $API/instance/connect/vetadmin -H "apikey: $KEY" \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['code'])" \
  | qrencode -t ANSIUTF8
```

⚠️ **Tené el teléfono listo antes de pedirlo**: el QR de WhatsApp caduca en
menos de un minuto. Abrí primero WhatsApp → Dispositivos vinculados → Vincular
un dispositivo, y recién ahí corré el comando. Si caducó, se vuelve a pedir con
el mismo comando; **no hay que recrear la instancia**.

Si la terminal es angosta el QR sale cortado: agrandá la ventana y pedilo de
nuevo. Alternativa, bajándolo como PNG:

```bash
curl -s $API/instance/connect/vetadmin -H "apikey: $KEY" \
  | python3 -c "import sys,json,base64; d=json.load(sys.stdin); \
      open('/tmp/qr.png','wb').write(base64.b64decode(d['base64'].split(',')[1]))"
```

Escaneá desde el WhatsApp del número que va a ser remitente →
Dispositivos vinculados. Confirmá:

```bash
curl -s $API/instance/connectionState/vetadmin -H "apikey: $KEY"
# tiene que decir "open"
```

Prueba de envío:

```bash
curl -X POST $API/message/sendText/vetadmin \
  -H "apikey: $KEY" -H 'Content-Type: application/json' \
  -d '{"number":"5492346690893","text":"Prueba desde el VPS"}'
```

🔴 **La sesión se cae, y en silencio.** Si desvinculan el dispositivo desde el
teléfono o si WhatsApp corta la sesión, los envíos dejan de funcionar sin que
nada avise: el que manda recibe un error, pero si nadie mira el log el corte es
invisible hasta que un cliente no aparece.

**El teléfono apagado un rato NO corta nada.** Evolution se vincula como
dispositivo companion (multidispositivo), así que manda sin pasar por el celular,
igual que WhatsApp Web. Lo que sí rompe: **si el teléfono pasa ~14 días sin
conectarse, WhatsApp desvincula los dispositivos companion** y hay que escanear
un QR nuevo.

A mano:

```bash
curl -s $API/instance/connectionState/vetadmin -H "apikey: $KEY"
```

**Patrón para que la app lo vigile sola** (implementado en Vet-Admin,
`server/src/whatsapp.js` + `recordatorios.js`; conviene copiarlo en la próxima
app que use esto):

- Consultar `connectionState` en cada pasada del planificador. Distinguir tres
  casos, no dos: vinculada, sesión caída, y **Evolution inalcanzable** —
  contenedor apagado, red mal, apikey equivocada— porque se arreglan distinto.
- **Avisar en la transición, no en cada pasada.** Con un chequeo cada 5 minutos,
  una sesión caída un fin de semana son casi 600 mails. Insistir cada tantas
  horas para que un aviso perdido no deje el problema invisible, y avisar también
  cuando se recupera.
- **Con la sesión caída, no intentar mandar.** Si los envíos no se marcan como
  hechos, salen solos cuando la sesión vuelva.
- Que falle el aviso (por ejemplo el mail) no puede tumbar el planificador.

## 4. Cómo la consume una app

La app tiene que estar en la red `evolution_net` y hablarle por DNS interno de
Docker — **no** por el puerto publicado:

```yaml
# docker-compose.yml de la app
services:
  server:
    networks:
      - <red propia de la app>
      - evolution_net
networks:
  evolution_net:
    external: true
```

Y en su `.env`:

```bash
EVOLUTION_URL=http://evolution:8080     # puerto interno, no el 8081
EVOLUTION_API_KEY=<la misma AUTHENTICATION_API_KEY>
EVOLUTION_INSTANCE=vetadmin             # el nombre que se creó en el paso 3
```

El endpoint para mandar texto es:

```
POST /message/sendText/<instancia>
apikey: <AUTHENTICATION_API_KEY>
{ "number": "549XXXXXXXXXX", "text": "..." }
```

`number` va sin `+` ni espacios. Para Argentina: `549` + área + abonado, sin el
0 inicial ni el 15.

### Instancias vivas

| Instancia | Número vinculado | Vinculada |
|---|---|---|
| `vetadmin` | 2346566306 | 16/09/2026 |

Para cambiar el número remitente hay que vincular otro WhatsApp escaneando un
QR nuevo; no es algo que se configure en la app que envía.

### Apps que lo usan

| Proyecto | Instancia | Para qué |
|---|---|---|
| Vet-Admin | `vetadmin` | Recordatorio de turno **el día anterior y una hora antes** (`server/src/recordatorios.js`) — ver [`../proyectos/vet-admin.md`](../proyectos/vet-admin.md) sección 9 |

## Notas

- **El puerto publicado (8081) es sólo para administrar**: dar de alta
  instancias, pedir el QR, diagnosticar. Una vez vinculado, se podría sacar el
  `ports:` del compose y dejar sólo la red interna.
- **Los `DATABASE_SAVE_*` vienen todos en true** y guardan el historial completo
  de mensajes, chats y contactos. Para notificaciones salientes eso hace crecer
  la base al pedo; el `.env.example` los deja apagados salvo el de la instancia.
- **`CACHE_REDIS_ENABLED` viene en true**, por eso el stack incluye Redis. Si se
  saca Redis hay que apagarlo explícitamente.
- **`CONFIG_SESSION_PHONE_CLIENT` es sólo la etiqueta** que ve el teléfono en
  Dispositivos vinculados. No tiene relación con el nombre de la instancia.
