# Vet-Admin — Infraestructura conocida

Relevado el 17 de agosto de 2026 directamente desde el VPS (no había documentación previa de este proyecto). Documento de contexto para administración del proyecto o para entregar a otra IA/administrador.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS y [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) para el plan de migración a multiempresa.

## 1. Qué es Vet-Admin

Sistema de gestión para veterinarias. Hoy es una **instancia única** (no multiempresa todavía) — a diferencia de Kinetic, no hay stack por cliente ni base separada por cliente. Es el próximo proyecto a migrar al modelo de Kinetic (ver plan de multiempresa).

## 2. Ubicación

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/vet-admin` |
| Storage persistente | `/srv/storage/vetadmin` (nombre real de la carpeta montada; ver nota de naming en `../plan-multiempresa-y-backups.md` sección 3) |

## 3. Contenedores

| Contenedor | Función | Puerto host |
|---|---|---|
| `vetadmin_server` | Backend (Node/Express + Prisma, SQLite) | **Ninguno publicado** — solo accesible dentro de la red Docker interna |
| `vetadmin_client` | Nginx sirve el frontend build + proxea `/api/` al server | `127.0.0.1:3008` |

El `client` tiene su propio `nginx.conf` interno que proxea `location /api/` a `http://server:4000` por la red Docker (`vetadmin_net`, bridge). Por eso `server` no necesita ningún puerto publicado al host — mismo patrón que `kinetic_<slug>_server`.

## 4. Base de datos

SQLite en volumen Docker nombrado (`sqlite_data`), montado en `/data` dentro de `vetadmin_server`. `DATABASE_URL=file:/data/vetadmin.db`.

## 5. Docker Compose

```yaml
services:
  server:
    build:
      context: ./server
    container_name: vetadmin_server
    restart: unless-stopped
    env_file:
      - ./server/.env
    environment:
      DATABASE_URL: file:/data/vetadmin.db
      STORAGE_ROOT: /srv/storage/vetadmin
    volumes:
      - ${STORAGE_ROOT_HOST:-../storage/vet-admin}:/srv/storage/vetadmin
      - sqlite_data:/data
    networks:
      - vetadmin_net

  client:
    build:
      context: ./client
    container_name: vetadmin_client
    restart: unless-stopped
    depends_on:
      - server
    ports:
      - "127.0.0.1:${CLIENT_PORT:-3008}:80"
    networks:
      - vetadmin_net

volumes:
  sqlite_data:

networks:
  vetadmin_net:
    driver: bridge
```

⚠️ **Historial:** originalmente `server` publicaba `${SERVER_PORT:-4010}:4000` y `client` publicaba `${CLIENT_PORT:-3008}:80` **sin restricción de host** (`0.0.0.0`), quedando accesibles directo desde Internet sin pasar por Nginx. Se corrigió el 17/08: se sacó el puerto de `server` (no lo necesita) y se restringió el de `client` a `127.0.0.1`.

## 6. Nginx del host

Archivo: `/etc/nginx/sites-available/vetadmin-frodosoft` (copia versionada: [`../nginx/vetadmin-frodosoft.conf`](../nginx/vetadmin-frodosoft.conf))

```nginx
server {
    listen 80;
    listen [::]:80;
    server_name vetadmin.frodosoft.com.ar;

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:3008;
        proxy_http_version 1.1;
        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_connect_timeout 60s;
        proxy_send_timeout    300s;
        proxy_read_timeout    300s;
    }
}
```

Como todavía es instancia única, hay un solo `location /` (sin slug). Cuando pase a multiempresa, va a necesitar `location /<slug>/` por cliente, igual que Kinetic.

## 7. DNS y HTTPS

`vetadmin.frodosoft.com.ar` → CNAME a `frodosoft.com.ar` en Cloudflare, **proxied**. HTTPS de punta a punta: Cloudflare termina el del navegador y vuelve a cifrar hacia el origen, que escucha en :443 con el certificado Origin wildcard (modo **Full (strict)** desde el 31/08; hasta entonces era Flexible y el tramo Cloudflare→VPS iba en texto plano). Ver [`../vps/seguridad.md`](../vps/seguridad.md) sección 1.

## 8. Comandos de diagnóstico

```bash
cd /srv/docker/vet-admin
docker compose ps
docker compose logs --tail=100 server
docker compose logs --tail=100 client

curl -I http://127.0.0.1:3008
curl -I -H "Host: vetadmin.frodosoft.com.ar" http://127.0.0.1/

sqlite3 <ruta al volumen sqlite_data>/vetadmin.db ".tables"

nginx -t
```

## 9. Servicios compartidos que usa

| Servicio | Red | Para qué |
|---|---|---|
| Relay SMTP (Mailgun) | `mail_net` | Recuperación de contraseña — ver [`../vps/mail.md`](../vps/mail.md) |
| Evolution API | `evolution_net` | Recordatorio de turno por WhatsApp, **el día anterior y una hora antes** — ver [`../vps/evolution.md`](../vps/evolution.md) |

Las dos redes son `external: true` en su `docker-compose.yml`: si no existen en
el VPS, el stack no levanta (`network <nombre> declared as external, but could
not be found`).

🔴 **El `server` necesita `TZ=America/Argentina/Buenos_Aires`**, ya fijado en su
compose. El turno guarda la fecha como medianoche UTC y la hora como texto, así
que el instante real se arma con el huso del proceso: en UTC —el default de
Docker— los recordatorios salen 3 horas corridos. Al arrancar, el server loguea
el huso que quedó activo y avisa si es UTC.

Instancia de Evolution: `vetadmin`, vinculada al **2346566306** desde el
16/09/2026. El número remitente es el del teléfono vinculado a esa instancia, no
algo que la app mande en cada pedido: para cambiarlo hay que escanear un QR
nuevo.

**Los dos avisos son bandas disjuntas** (de 1440 a 60 minutos antes, y de 60 a
0), no ventanas acumulativas. Por eso un turno cargado media hora antes recibe
un solo mensaje en vez de los dos juntos. Cada banda tiene su columna en
`Turno`, que es lo que evita el doble envío.

⚠️ **El número al que se deriva al cliente NO es el remitente.** La línea de
Evolution es para envíos automáticos y no se lee; el mensaje invita a escribir a
otro número, que se carga en la app en Configuración → Datos de la veterinaria
(`Clinica.whatsappContacto`). Si queda vacío, el mensaje sale sin el enlace.

## 10. Pendientes

- Migrar al modelo multiempresa de Kinetic: una DB SQLite por cliente, un stack Docker por cliente, storage en `/srv/storage/vetadmin/<slug>/` (o el nombre final que se defina), rutas `vetadmin.frodosoft.com.ar/<slug>/` en Nginx. Trabajo de código, no de infra — ver `../plan-multiempresa-y-backups.md` sección 5.
- Backups (DB + storage) — esquema definido en [`../vps/backups.md`](../vps/backups.md), falta desplegarlo. **Vet-Admin es la excepción del esquema**: su SQLite está en un volumen Docker nombrado en vez de un bind mount bajo `/srv/storage/`, así que no entra en el descubrimiento automático y tiene que estar listada a mano en el script. Migrarla a bind mount (`/srv/storage/vetadmin/database/vetadmin.db`) la dejaría igual que Kinetic y Facturacion-Web.
- Confirmar naming definitivo de la carpeta de storage (`vetadmin` vs `vet-admin`) para que quede consistente entre el nombre del proyecto (`vet-admin`) y el de su storage (`vetadmin`).
