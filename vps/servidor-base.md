# VPS – Datos base del servidor

Estado relevado al 13 de agosto de 2026, durante la instalación y migración de Facturacion-Web (primer proyecto alojado en este VPS).

## 1. VPS y sistema base

| Elemento | Estado / valor |
|---|---|
| Proveedor | Hostinger VPS |
| Hostname | srv1901284 |
| Sistema operativo | Ubuntu 24.04.4 LTS (Noble Numbat) |
| Kernel observado | Linux 6.8.0-137-generic x86_64 |
| Virtualización | KVM / QEMU |
| RAM | 7.8 GiB |
| Disco raíz | aprox. 96 GB ext4 |
| IP pública IPv4 | 179.198.127.11 |
| Zona horaria | America/Argentina/Buenos_Aires (-03) |
| Usuario administrativo | root |

El reloj del sistema está sincronizado mediante NTP. Docker está habilitado para iniciar con el sistema (systemd).

## 2. Estructura principal del servidor

Rutas base creadas para alojar múltiples proyectos:

```
/srv/docker
/srv/storage
/srv/storage/frodosoft       # específico de facturacion-web (renombrado 17/08, antes "clientes")
/srv/backups
/srv/scripts
```

Convención: cada proyecto vive en `/srv/docker/<proyecto>`; los datos persistentes que no deben ir dentro del código (certificados, archivos subidos por usuarios, etc.) se guardan fuera del contenedor, típicamente bajo `/srv/storage/<proyecto o dato>`.

## 3. Docker

| Componente | Versión observada |
|---|---|
| Docker | 29.7.2 |
| Docker Compose | v5.4.0 |

Docker está habilitado mediante systemd para iniciar junto con el sistema.

## 4. Nginx (reverse proxy único del VPS)

Se instaló Nginx directamente en Ubuntu (no en Docker) como reverse proxy central para todos los proyectos alojados. Los contenedores **no** exponen sus puertos a Internet: Docker los publica únicamente en `127.0.0.1` y Nginx recibe las conexiones públicas.

**HTTPS de punta a punta (31/08):** Nginx escucha en **443** con un certificado Origin de Cloudflare (wildcard, 15 años) y redirige 80 → 443. Cloudflare pasa a modo **Full (strict)**, así el tramo Cloudflare→VPS deja de viajar en texto plano. El sitio catch-all (`server_name _;`) **ya no sirve la app por IP pelada** — devolvía una vía para saltear Cloudflare por completo. Detalle y runbook: [`seguridad.md`](seguridad.md).

Sitios configurados en `/etc/nginx/sites-available/` (copia versionada en [`../nginx/`](../nginx/) de este repo — ver sección 8.1):

| Sitio | Archivo de sitio | Sirve |
|---|---|---|
| `landing-frodosoft` | `/etc/nginx/sites-available/landing-frodosoft` | Landing de Frodosoft (`www.frodosoft.com.ar`; el apex redirige a `www`) — ver `../proyectos/landing.md` |
| `app-frodosoft` | `/etc/nginx/sites-available/app-frodosoft` | Facturacion-Web, una ruta por empresa (`app.frodosoft.com.ar/<Empresa>/`) — ver `../proyectos/facturacion-web.md` |
| `kinetic-frodosoft` | `/etc/nginx/sites-available/kinetic-frodosoft` | Kinetic, una ruta por cliente (`kinetic.frodosoft.com.ar/<slug>/`) — ver `../proyectos/kinetic.md` |
| `vetadmin-frodosoft` | `/etc/nginx/sites-available/vetadmin-frodosoft` | Vet-Admin (`vetadmin.frodosoft.com.ar/`) — ver `../proyectos/vet-admin.md` |
| `monitoreos-frodosoft` | `/etc/nginx/sites-available/monitoreos-frodosoft` | Monitoreos (`monitoreos.frodosoft.com.ar/`) — ver `../proyectos/monitoreos.md` |
| `admin-portainer` | `/etc/nginx/sites-available/admin-portainer` | Portainer (`portainer.frodosoft.com.ar`) — ver sección 5 |
| `admin-filebrowser` | `/etc/nginx/sites-available/admin-filebrowser` | File Browser (`files.frodosoft.com.ar`) — ver sección 5 |
| `admin-cloudbeaver` | `/etc/nginx/sites-available/admin-cloudbeaver` | CloudBeaver (`db.frodosoft.com.ar`) — ver sección 5 |
| `correo-frodosoft` | `/etc/nginx/sites-available/correo-frodosoft` | Webmail de poste.io (`correo.frodosoft.com.ar`) — ver [`correo.md`](correo.md). **Sin desplegar** |
| `admin-tools-index` | `/etc/nginx/sites-available/admin-tools-index` | Página índice con los links a las tres herramientas (`tools.frodosoft.com.ar`) — ver sección 5 |
| `facturacion-web` | `/etc/nginx/sites-available/facturacion-web` | Sitio por defecto (`server_name _;`). **Devuelve `444`**: ya no sirve ninguna app por IP pelada |

Retiradas las rutas legacy `/kinetic/<slug>/` que vivían dentro de `facturacion-web` (17/08). El sitio `admin-tools` quedó reemplazado por los tres `admin-*` de arriba y **ya está retirado** (verificado el 11/09: no figura en `sites-enabled` y no hay nada escuchando en 8443/8081/8979).

**DNS y SSL/TLS de Cloudflare (actualizado 31/08):** todos los subdominios son CNAME a `frodosoft.com.ar`, **proxied** (nube naranja).

⚠️ El modo SSL/TLS es **Full (strict)** desde el 31/08 — antes era "Flexible". **No volver a Flexible**: Nginx ahora escucha en 443 con certificado Origin y redirige el 80, así que Flexible haría que Cloudflare hable HTTP contra un puerto que solo redirige, generando un bucle de redirecciones. Ver [`seguridad.md`](seguridad.md) sección 1.

`frodosoft.com.ar` y `www.frodosoft.com.ar` pasaron a **proxied** el 21/10, con la landing (`landing-frodosoft`). El único registro que sigue en DNS only con la IP del VPS es `mx.frodosoft.com.ar`, a propósito: Cloudflare no proxea SMTP — ver [`seguridad.md`](seguridad.md) sección 4.

### Alta de un subdominio nuevo

El certificado de origen es **wildcard** (`frodosoft.com.ar` y
`*.frodosoft.com.ar`), así que un subdominio nuevo **no necesita emitir ni
copiar ningún certificado**: alcanza con el DNS y el sitio de Nginx.

1. En Cloudflare, `CNAME` del subdominio a `frodosoft.com.ar`, **proxied**
   (nube naranja).
2. Verificar que resuelve por Cloudflare y no por el VPS:
   `dig +short <sub>.frodosoft.com.ar` tiene que devolver IPs de Cloudflare
   (104.x / 172.6x), **no** `179.198.127.11`. Con la nube gris el navegador
   llega directo al origen y el certificado Origin no lo valida nadie: el
   sitio sale con advertencia.
3. Copiar el molde de abajo a `/etc/nginx/sites-available/<nombre>`, enlazarlo
   en `sites-enabled/`, y `nginx -t && systemctl reload nginx`.
4. Comprobar: `curl -sI https://<sub>.frodosoft.com.ar` → `200`, y
   `curl -sI http://<sub>.frodosoft.com.ar` → `301`.

🔴 **`nginx -t` antes del reload, siempre.** Nginx es el proxy único del VPS:
un error de sintaxis en un sitio nuevo impide recargar y se lleva puestas
**todas** las apps, no solo la que se estaba dando de alta.

```nginx
server {
    listen 80;
    listen [::]:80;
    server_name SUBDOMINIO.frodosoft.com.ar;
    return 301 https://$host$request_uri;
}

server {
    # "listen ... ssl http2" y no "http2 on;": nginx 1.24 en este VPS.
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name SUBDOMINIO.frodosoft.com.ar;

    include snippets/ssl-origen.conf;

    client_max_body_size 50M;

    location / {
        proxy_pass http://127.0.0.1:PUERTO;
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

El `include snippets/ssl-origen.conf` trae las rutas del certificado,
`ssl_protocols TLSv1.2 TLSv1.3`, los ciphers, la caché de sesión y las
cabeceras de seguridad (HSTS, `X-Content-Type-Options`, `X-Frame-Options`,
`Referrer-Policy`) — por eso ningún sitio repite esa configuración.

`client_max_body_size` se ajusta por app según lo que suba; Monitoreos usa
100M por las fotos. ⚠️ **Cloudflare corta en 100 MB** en el plan gratuito, así
que ese es el techo real aunque Nginx permita más.

PUERTO sale de la tabla de la sección 5 — elegir uno libre y **agregarlo ahí**.

## 5. Herramientas de administración

Portainer, File Browser y CloudBeaver se exponen **por subdominio con HTTPS vía Cloudflare** (31/08), con Basic Auth como segunda capa además del login propio de cada herramienta:

| Herramienta | Compose | Backend (loopback) | Acceso público |
|---|---|---|---|
| Portainer CE | [`portainer/docker-compose.yml`](portainer/docker-compose.yml) | `127.0.0.1:9443` (HTTPS autofirmado) | `https://portainer.frodosoft.com.ar` |
| File Browser | [`filebrowser/docker-compose.yml`](filebrowser/docker-compose.yml) | `127.0.0.1:8080` | `https://files.frodosoft.com.ar` |
| CloudBeaver (Facturacion-Web + Vet-Admin + Kinetic/VanesaRodriguez) | [`../proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](../proyectos/facturacion-web-cloudbeaver/docker-compose.yml) | `127.0.0.1:8978` | `https://db.frodosoft.com.ar` |

Sitios de Nginx: [`../nginx/admin-portainer.conf`](../nginx/admin-portainer.conf), [`admin-filebrowser.conf`](../nginx/admin-filebrowser.conf), [`admin-cloudbeaver.conf`](../nginx/admin-cloudbeaver.conf), más [`admin-tools-index.conf`](../nginx/admin-tools-index.conf) que sirve `tools.frodosoft.com.ar`, una página con los tres links (única puerta que recordar). Usuario/contraseña de Basic Auth en `/etc/nginx/.htpasswd_admin_tools` (nunca commitear ese archivo).

**Esquema anterior, ya retirado:** los puertos `8443`/`8081`/`8979` servían HTTP plano, con la contraseña de Basic Auth viajando en texto claro en cada request, y sin pasar por Cloudflare. Como Portainer equivale a root en la máquina y File Browser ve las claves privadas, era el riesgo más grande del VPS. Cerrado por completo el 11/09 (verificado): sitio viejo retirado, nada escuchando en esos puertos, reglas borradas de UFW y contraseña rotada. Detalle y runbook: [`seguridad.md`](seguridad.md) sección 2.

💡 Mejora recomendada, todavía no aplicada: **Cloudflare Access** delante de estos tres subdominios (gratis hasta 50 usuarios). Autentica en el borde, así una request no autenticada nunca llega al VPS — ver `seguridad.md` sección 2.3.

### Las dos contraseñas, que no son la misma

Confundirlas hace perder tiempo, porque el síntoma es idéntico ("no puedo entrar"):

| Lo que se ve | Cuál es | Dónde vive |
|---|---|---|
| Cuadrito gris del navegador, sin diseño, antes de cargar la página | **Basic Auth de Nginx** | `/etc/nginx/.htpasswd_admin_tools` |
| Página con el logo de la herramienta y campos estilizados | **Login propio** de Portainer / File Browser / CloudBeaver | La base de cada herramienta |

#### Resetear la Basic Auth

```bash
# De donde sale el nombre del archivo: de Nginx, no de la memoria
grep -rn "auth_basic_user_file" /etc/nginx/sites-enabled/
cat /etc/nginx/.htpasswd_admin_tools        # usuarios (hashes, no contraseñas)

htpasswd /etc/nginx/.htpasswd_admin_tools admin
```

La pide por teclado dos veces, así que no queda en el historial. **No hace falta recargar Nginx**: el archivo se lee en cada request.

🔴 **Nunca con `-c`** si el archivo ya existe: `-c` lo *recrea* y borra a los demás usuarios. Y si `htpasswd` responde `cannot modify file ...; use '-c' to create it`, la respuesta correcta no es agregar `-c` sino **revisar la ruta**: casi siempre es un error de tipeo. Pasó el 29/10 con `.htpasswd_admin_tool` sin la `s` final — de haber puesto `-c`, se habría creado un archivo nuevo con el nombre equivocado, Nginx habría seguido leyendo el viejo, y la contraseña habría parecido cambiada sin estarlo.

#### Resetear el login de File Browser

Su base es BoltDB y se bloquea mientras el contenedor corre, así que hay que pararlo. Las rutas (`/config/settings.json`, `/database/filebrowser.db`) salen de `docker logs filebrowser` en las primeras líneas. El entrypoint de la imagen es `/init.sh`, no el binario, así que hay que saltearlo:

```bash
docker stop filebrowser                     # si estuviera corriendo

docker run --rm --user 0:0 \
  -v filebrowser_database:/database -v filebrowser_config:/config \
  --entrypoint /filebrowser filebrowser/filebrowser:latest \
  -d /database/filebrowser.db users ls

NUEVA="$(openssl rand -base64 18)"; echo "GUARDALA: $NUEVA"
docker run --rm --user 0:0 \
  -v filebrowser_database:/database -v filebrowser_config:/config \
  --entrypoint /filebrowser filebrowser/filebrowser:latest \
  -d /database/filebrowser.db users update <usuario> --password "$NUEVA"

docker start filebrowser
```

### ⚠️ File Browser: archivado, y apagado desde el 21/10/2026

El propio programa lo avisa al arrancar:

> *The project is archived on 2026-09-01, after which there will be no further releases and no security fixes. **Known unfixed issues** are at github.com/filebrowser/filebrowser/security/advisories*

No son fallas hipotéticas futuras: son vulnerabilidades ya publicadas que no se van a arreglar. Y esta es la herramienta con más acceso del VPS — monta `/` (no `/srv`) y corre como root, ver [`seguridad.md`](seguridad.md) sección 2b.

Está **detenido** desde el 21/10 (`Exited (0)`, parado a mano). No se extrañó.

**Alternativa recomendada, sin instalar nada: SFTP sobre el SSH que ya existe.** Cualquier cliente gráfico (FileZilla, WinSCP, Cyberduck, o el explorador del sistema) con `sftp://root@179.198.127.11` da exactamente la misma ventana de arrastrar archivos, con la credencial de siempre y **cero superficie adicional**. File Browser no ofrecía nada que SSH no diera; solo evitaba abrir otro programa.

Para volver a levantarlo si hiciera falta: `docker start filebrowser`.

Alternativa que sigue disponible como repliegue: acceso solo por túnel SSH (`ssh -L <puerto>:127.0.0.1:<puerto> root@179.198.127.11`). Es la vía de emergencia si algo rompe los subdominios — funciona aunque UFW tenga los puertos cerrados, porque el túnel viaja dentro de la conexión SSH.

**Por qué un subdominio por herramienta y no `tools.frodosoft.com.ar/<herramienta>/`:** Portainer no soporta servirse bajo un prefijo de ruta — asume estar en la raíz del dominio, así que sus assets y llamadas a la API salen apuntando a `/` y la interfaz queda rota. File Browser (`--baseurl`) y CloudBeaver (`rootURI`) sí lo soportan, pero reconfigurarlos para ahorrar dos registros DNS, con Portainer quedando afuera igual, no compensa. Si se quiere una única puerta de entrada, la forma barata es una página en `tools.frodosoft.com.ar` con los tres links.

### Reparto de puertos en loopback

🔴 **Mirar esto antes de publicar un puerto nuevo.** Todo se publica en
`127.0.0.1`, así que dos servicios que elijan el mismo puerto chocan. Ya pasó:
Evolution API se documentó primero en el 8080 sin mirar, y ese lo tiene File
Browser — el síntoma fue que `curl` devolvía el HTML de File Browser en vez del
JSON de Evolution.

| Puerto | Servicio |
|---|---|
| 3007 | Facturacion-Web — client |
| 3008 | Vet-Admin — client |
| 3010 | Kinetic — client |
| 3011 | Kinetic — segunda instancia |
| 3020 | Facturacion-Web — client (GreenBox) |
| 3021 | Monitoreos |
| 4000 | Facturacion-Web — server |
| 8080 | File Browser |
| 8081 | Evolution API (libre desde el 11/09, lo usaba el esquema admin retirado) |
| 8978 | CloudBeaver |
| 9443 | Portainer CE |

Los `server` de Vet-Admin, Kinetic y los clientes nuevos **no publican puerto**:
se los alcanza por la red interna de Docker. Esa es la convención preferida —
publicar sólo lo que de verdad tiene que entrar desde afuera.

Lo que está tomado de verdad, en el servidor:

```bash
ss -tlnp | grep 127.0.0.1
```

## 6. Seguridad y exposición actual

- SSH escucha en el puerto 22 (acceso remoto confirmado). **Pendiente endurecerlo** — ver [`seguridad.md`](seguridad.md) sección 3.
- **UFW está activo**. Reglas al 11/09, verificadas: **solo `22`, `80` y `443`** (IPv4 e IPv6). Los puertos `8443`/`8081`/`8979` de las herramientas admin se borraron al pasar a subdominios. Los puertos internos de cada proyecto (3007, 3008, 3010, 3011, 3020, 4000, etc.) **no** tienen regla propia — no hace falta, porque están en `127.0.0.1` y UFW ni los ve.
- Las tres apps se sirven **solo por HTTPS**, con HSTS activo, y el tramo Cloudflare→VPS también va cifrado (Full strict). Ya no hay ninguna vía HTTP plana hacia una app: el catch-all devuelve `444`.
- Los puertos internos de cada proyecto deben quedar vinculados a loopback (`127.0.0.1`), nunca expuestos directamente a Internet.

### 🔴 UFW **no** protege los puertos publicados por Docker

Esto contradice lo que uno esperaría y conviene tenerlo claro antes de publicar cualquier puerto en `0.0.0.0`:

Docker escribe sus propias reglas de iptables (`DOCKER`, en las cadenas `nat`/`FORWARD`). Las reglas de UFW viven en `INPUT`, que **el tráfico hacia un contenedor no atraviesa**. Consecuencia:

- Un `ports: - "8080:80"` queda **accesible desde Internet aunque UFW lo niegue**.
- Y a la inversa, un `ufw allow` sobre un puerto de contenedor no habilita nada: ya estaba abierto.

Hasta ahora no importó porque **todos** los contenedores de este VPS publican en `127.0.0.1`, donde el problema no existe. El primero que publica en `0.0.0.0` es poste.io con el puerto 25 (ver [`correo.md`](correo.md)), y ahí es deliberado: el correo entrante tiene que llegar de cualquier servidor del mundo.

**La regla práctica:** en este VPS, lo que decide si un puerto está expuesto es el `ports:` del compose, no UFW. Antes de poner un puerto en `0.0.0.0` hay que estar seguro de que se quiere público de verdad. Para auditar lo que está realmente expuesto no alcanza con `ufw status`:

```bash
ss -tlnp | grep -v '127.0.0.1\|\[::1\]'    # lo que escucha fuera de loopback
```
- Los secretos (`JWT_SECRET`, credenciales de base de datos, tokens, etc.) deben mantenerse en archivos `.env` en el servidor y **nunca** incluirse en documentación compartida ni en repositorios.

## 7. Pendientes generales del VPS

- Endurecer acceso SSH (clave, sin password, fail2ban) — configs escritos y validados, **falta desplegarlos**: ver [`seguridad.md`](seguridad.md) sección 3.
- Poner Cloudflare Access delante de las herramientas admin (hoy Basic Auth sobre HTTPS, que ya es aceptable) — ver [`seguridad.md`](seguridad.md) sección 2.3.
- Endurecer SSH (clave, sin password, fail2ban) — ver [`seguridad.md`](seguridad.md) sección 3.
- Ocultar la IP real y restringir Nginx a los rangos de Cloudflare — ver [`seguridad.md`](seguridad.md) sección 4.
- Prueba de restore real desde un backup (nunca se hizo) — ver [`backups.md`](backups.md) sección 12.
- Activar los snapshots de Hostinger para poder restaurar la máquina entera — ver [`backups.md`](backups.md) sección 10.
- Desplegar el relay SMTP compartido (Mailgun) — ver sección 9.

## 8. Cómo desplegar las herramientas de este repo en el VPS

Este repo (`Infra-Notes-VPS-Hostinger`) es la fuente de verdad de los `docker-compose.yml` de las herramientas del VPS (Portainer, File Browser, CloudBeaver, relay SMTP, Evolution API). Clonarlo en el servidor y levantar cada herramienta desde ahí, en vez de recrear los archivos a mano:

```bash
git clone https://github.com/JP-Rev/Infra-Notes-VPS-Hostinger /srv/infra-notes
cd /srv/infra-notes/vps/portainer && docker compose up -d
cd /srv/infra-notes/vps/filebrowser && docker compose up -d
cd /srv/infra-notes/proyectos/facturacion-web-cloudbeaver && docker compose up -d

# Evolution API necesita su .env y la red compartida creada antes:
docker network create evolution_net
cd /srv/infra-notes/vps/evolution && cp .env.example .env   # completar las claves
docker compose up -d
```

Para actualizar más adelante: `cd /srv/infra-notes && git pull`.

## 9. Relay SMTP compartido (Mailgun)

Contenedor Postfix (`boky/postfix`) en `/srv/docker/mail` que cualquier app del VPS puede usar para mandar mail (recuperación de contraseña, notificaciones), sin que cada una guarde sus propias credenciales de Mailgun. Dominio verificado: `mail.frodosoft.com.ar`.

Documento completo, con el detalle de cómo conectarse desde una app dentro de un contenedor Docker (no es simplemente `localhost:2525`) y el estado por app: [`mail.md`](mail.md). Compose: [`mail/docker-compose.yml`](mail/docker-compose.yml).

## 10. Pasarela de WhatsApp compartida (Evolution API)

✅ **Operativo desde el 16/09/2026**, instancia `vetadmin` vinculada y envío real
confirmado.

Contenedor de [Evolution API](https://github.com/evolution-foundation/evolution-api)
en **`/srv/infra-notes/vps/evolution`** que mantiene abierta una sesión de
WhatsApp y expone una API HTTP, para que cualquier app del VPS mande mensajes
sin vincular su propio número. Requiere Postgres y Redis propios, incluidos en
su compose.

⚠️ Corre desde el clon de este repo, igual que Portainer y File Browser, y **no**
desde `/srv/docker/evolution` — esa carpeta fue un primer intento y quedó
retirada. Las dos tenían el mismo basename, así que Compose las resolvía al
mismo nombre de proyecto y un `up` desde una podía recrear los contenedores de
la otra; por eso el compose ahora fija `name: evolution` explícito (mismo
problema que la sección 0b de [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md)).

Las apps le hablan contenedor a contenedor por la red compartida
`evolution_net`, igual que con el relay de mail. **El número remitente es el del
teléfono vinculado a cada instancia**, no algo que la app mande en cada pedido.

Documento completo, con el alta de instancias, el QR y cómo la consume una app:
[`evolution.md`](evolution.md). Compose: [`evolution/docker-compose.yml`](evolution/docker-compose.yml).

## 11. Backups

Tres piezas, con perfiles distintos, cada una con su script en [`scripts/`](scripts/) — todas dejan copia local en `/srv/backups` **y** copia cifrada en OneDrive:

| Qué | Script | Cómo |
|---|---|---|
| Bases SQLite (una por cliente/empresa) | `backup-databases.sh` | Snapshot consistente con la API de backup online de SQLite (no `cp`, que con WAL puede dar un archivo corrupto) + `integrity_check`; 7 diarios + 4 semanales |
| Archivos de `/srv/storage` | `backup-storage.sh` | `rclone sync` incremental con `--backup-dir`, para que un borrado no se propague al backup |
| Configuración del VPS | `backup-config.sh` | Tarball con `.env` de cada cliente, secretos, Nginx, cron, UFW |

Las bases **se descubren solas** bajo `/srv/storage/*/*/database/`: los clientes nuevos entran al backup sin que nadie edite el script.

🔴 **Regla de oro**: cualquier dato persistente de cualquier app tiene que vivir bajo `/srv/storage/<app>/`. Lo que quede afuera no se respalda. (Vet-Admin tenía su storage apuntando fuera de ese árbol por un default relativo — corregido el 28/08.)

**Para restaurar la máquina entera** no sirven estos scripts: se usan los snapshots de Hostinger, a nivel hipervisor.

✅ **Desplegado y andando desde el 28/08/2026**: los tres scripts en `/srv/scripts/`, cron diario, y copia cifrada en OneDrive (remote `backup-cifrado`, crypt sobre `onedrive-vps-backups`). Cifrado verificado — Microsoft solo ve nombres opacos.

Documento completo (instalación, configuración de rclone/OneDrive, cron, procedimiento de restore, estado del despliegue): [`backups.md`](backups.md).

⚠️ La contraseña y el salt del remote `crypt` **no están en el VPS ni en este repo** (están en el gestor de contraseñas del operador). Sin ellas, los backups de OneDrive son irrecuperables.
