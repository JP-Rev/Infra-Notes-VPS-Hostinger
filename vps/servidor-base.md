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
| `pedidosaxion-com-ar` | `/etc/nginx/sites-available/pedidosaxion-com-ar` | Pedidos Axion (`pedidosaxion.com.ar/`, con `www` → sin `www`). **Dominio propio**: usa `snippets/ssl-origen-pedidosaxion.conf`, no el snippet compartido — ver `../proyectos/pedidosaxion.md` |
| `admin-portainer` | `/etc/nginx/sites-available/admin-portainer` | Portainer (`portainer.frodosoft.com.ar`) — ver sección 5 |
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

⚠️ Esto vale para **subdominios de `frodosoft.com.ar`**. Para un **dominio
propio** hay que emitir un certificado Origin para ese dominio y darle su
propio snippet TLS: el wildcard no lo cubre. El procedimiento completo
(delegación en NIC.ar incluida) está en el repo de Pedidos Axion,
`docs/migracion-vps.md` sección 9, y resumido en
[`../proyectos/pedidosaxion.md`](../proyectos/pedidosaxion.md) sección 6.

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

Portainer y CloudBeaver se exponen **por subdominio con HTTPS vía Cloudflare** (31/08), con Basic Auth como segunda capa además del login propio de cada herramienta. File Browser también estaba acá hasta que se retiró el 29/10 — ver más abajo.

| Herramienta | Compose | Backend (loopback) | Acceso público |
|---|---|---|---|
| Portainer CE | [`portainer/docker-compose.yml`](portainer/docker-compose.yml) | `127.0.0.1:9443` (HTTPS autofirmado) | `https://portainer.frodosoft.com.ar` |
| CloudBeaver (Facturacion-Web + Vet-Admin + Kinetic/VanesaRodriguez) | [`../proyectos/facturacion-web-cloudbeaver/docker-compose.yml`](../proyectos/facturacion-web-cloudbeaver/docker-compose.yml) | `127.0.0.1:8978` | `https://db.frodosoft.com.ar` |

Sitios de Nginx: [`../nginx/admin-portainer.conf`](../nginx/admin-portainer.conf), [`admin-cloudbeaver.conf`](../nginx/admin-cloudbeaver.conf), más [`admin-tools-index.conf`](../nginx/admin-tools-index.conf) que sirve `tools.frodosoft.com.ar`, una página con los links (única puerta que recordar). Usuario/contraseña de Basic Auth en `/etc/nginx/.htpasswd_admin_tools` (nunca commitear ese archivo).

**Esquema anterior, ya retirado:** los puertos `8443`/`8081`/`8979` servían HTTP plano, con la contraseña de Basic Auth viajando en texto claro en cada request, y sin pasar por Cloudflare. Como Portainer equivale a root en la máquina y File Browser ve las claves privadas, era el riesgo más grande del VPS. Cerrado por completo el 11/09 (verificado): sitio viejo retirado, nada escuchando en esos puertos, reglas borradas de UFW y contraseña rotada. Detalle y runbook: [`seguridad.md`](seguridad.md) sección 2.

💡 Mejora recomendada, todavía no aplicada: **Cloudflare Access** delante de estos tres subdominios (gratis hasta 50 usuarios). Autentica en el borde, así una request no autenticada nunca llega al VPS — ver `seguridad.md` sección 2.3.

### Las dos contraseñas, que no son la misma

Confundirlas hace perder tiempo, porque el síntoma es idéntico ("no puedo entrar"):

| Lo que se ve | Cuál es | Dónde vive |
|---|---|---|
| Cuadrito gris del navegador, sin diseño, antes de cargar la página | **Basic Auth de Nginx** | `/etc/nginx/.htpasswd_admin_tools` |
| Página con el logo de la herramienta y campos estilizados | **Login propio** de Portainer o CloudBeaver | La base de cada herramienta |

#### Resetear la Basic Auth

```bash
# De donde sale el nombre del archivo: de Nginx, no de la memoria
grep -rn "auth_basic_user_file" /etc/nginx/sites-enabled/
cat /etc/nginx/.htpasswd_admin_tools        # usuarios (hashes, no contraseñas)

htpasswd /etc/nginx/.htpasswd_admin_tools admin
```

La pide por teclado dos veces, así que no queda en el historial. **No hace falta recargar Nginx**: el archivo se lee en cada request.

🔴 **Nunca con `-c`** si el archivo ya existe: `-c` lo *recrea* y borra a los demás usuarios. Y si `htpasswd` responde `cannot modify file ...; use '-c' to create it`, la respuesta correcta no es agregar `-c` sino **revisar la ruta**: casi siempre es un error de tipeo. Pasó el 29/10 con `.htpasswd_admin_tool` sin la `s` final — de haber puesto `-c`, se habría creado un archivo nuevo con el nombre equivocado, Nginx habría seguido leyendo el viejo, y la contraseña habría parecido cambiada sin estarlo.

### Archivos del VPS: SFTP, no una herramienta web

**File Browser se retiró el 29/10/2026.** Para mover, ver o editar archivos del servidor se usa **SFTP sobre el SSH que ya existe**: FileZilla, WinSCP, Cyberduck o el explorador del sistema, con

```
sftp://root@179.198.127.11      (puerto 22)
```

Mismo acceso que daba File Browser, misma credencial de siempre, **cero superficie adicional**. Y sin límite de 100 MB: la subida no pasa por Cloudflare.

⚠️ En FileZilla hay que elegir **"SFTP - SSH File Transfer Protocol"**, no FTP ni FTPS. FTP a secas manda la contraseña en texto plano y además el VPS no tiene servidor FTP, así que fallaría igual.

⚠️ FileZilla guarda las contraseñas **en texto plano** en su `sitemanager.xml` salvo que se configure una clave maestra (*Edición → Opciones → Interfaz → Contraseñas → Proteger con una contraseña maestra*). Conviene hacerlo: es la credencial de root del servidor.

ℹ️ Cuando se despliegue el endurecimiento de SSH ([`seguridad.md`](seguridad.md) sección 3), que deshabilita el ingreso por contraseña, hay que cambiar FileZilla a autenticación **por archivo de clave** y cargar la clave privada. Si un día deja de conectar, es por eso.

#### Por qué se retiró

El propio programa lo avisaba en cada arranque:

> *The project is archived on 2026-09-01, after which there will be no further releases and no security fixes. **Known unfixed issues** are at github.com/filebrowser/filebrowser/security/advisories*

No eran fallas hipotéticas futuras: vulnerabilidades ya publicadas que no se iban a arreglar nunca. Y era la herramienta con más acceso del VPS — montaba `/` (no `/srv`) y corría como root, detrás de una sola Basic Auth. Ver [`seguridad.md`](seguridad.md) sección 2b.

Había quedado apagado desde el 21/10 sin que nadie lo extrañara, lo que confirmó que no hacía falta. El puerto `8080` y el subdominio `files.frodosoft.com.ar` quedaron libres.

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
| 3022 | Pedidos Axion — web (el server no publica puerto) |
| 4000 | Facturacion-Web — server |
| 8080 | *(libre desde el 29/10, lo usaba File Browser)* |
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

## 6b. Mantenimiento: actualizaciones y reinicios

### El sistema operativo

`unattended-upgrades` está activo e instala solo las actualizaciones de **seguridad**. El resto se aplica a mano, cada tanto:

```bash
apt update && apt list --upgradable
apt upgrade
```

Los paquetes que quedan sin subir y reaparecen día tras día suelen ser *phased updates*: Canonical los libera por tandas (10%, 25%, 50% de las máquinas) para detectar regresiones. **No se fuerzan, se esperan** — llegan solos en días.

### El prompt de `cloud.cfg`: siempre `N`

Cada actualización de `cloud-init` pregunta qué hacer con `/etc/cloud/cloud.cfg`, porque Hostinger lo modificó al aprovisionar el VPS y `apt` no pisa un archivo de configuración editado sin consultar:

```
*** cloud.cfg (Y/I/N/O/D/Z) [default=N] ?
```

**La respuesta es `N` (o Enter): conservar el nuestro.** `apt` deja el suyo al lado como `.dpkg-dist` sin tocar nada. La diferencia real, verificada el 30/10:

```yaml
# El del VPS (Hostinger)      # El que trae Ubuntu
default_user:                 default_user:
  name: root                    name: ubuntu
  lock_passwd: False            lock_passwd: True
```

Hostinger dejó `root` como usuario por defecto con ingreso por contraseña: es cómo se entra hoy. El resto del diff es solo `arm64` cambiando de lista de arquitecturas, irrelevante en amd64.

Elegir `Y` **no** dejaría a nadie afuera de inmediato —ese bloque solo se usa cuando cloud-init *crea* el usuario, en el primer arranque, y la cuenta `root` ya existe— pero sí importaría al reconstruir la máquina o restaurar un snapshot de Hostinger, donde cloud-init corre de cero. No hay ningún motivo para cambiar la configuración del proveedor por un default genérico.

Para ver el diff antes de decidir, en cualquier momento:

```bash
diff -u /etc/cloud/cloud.cfg /etc/cloud/cloud.cfg.dpkg-dist
```

ℹ️ Ese `lock_passwd: False` es, además, el estado que cambiaría el endurecimiento de SSH pendiente ([`seguridad.md`](seguridad.md) sección 3): hoy root entra por contraseña.

### 🔴 La trampa: instalado no es lo mismo que activo

Un kernel nuevo se instala sin reiniciar, y **el VPS sigue ejecutando el viejo hasta que alguien lo reinicia**. En `apt` figura parchado; en memoria corre el código vulnerable. No hay ningún síntoma: todo anda bien, y por eso nadie se entera.

El sistema deja la pista en un archivo:

```bash
ls /var/run/reboot-required && cat /var/run/reboot-required.pkgs
uname -r        # el kernel que corre AHORA, no el instalado
```

Desde el 30/10, **el mail diario de backup lo avisa solo**: si hay reinicio pendiente, el informe abre con un recuadro ámbar y la sección "Estado del sistema" lo marca en rojo, con los paquetes que lo piden. Se eligió ese canal porque es el único mail de la infraestructura que se lee todos los días.

### Reiniciar el VPS

Reiniciar para el kernel significa cortar las apps de los clientes unos minutos. Es menos dramático de lo que suena, y hay evidencia: el 21/10 una actualización de `docker-ce` reinició el demonio y **los 19 contenedores volvieron solos** gracias a `restart: unless-stopped`, cuatro de ellos reportando `healthy`.

Conviene hacerlo con método:

```bash
# 1. Antes: que el backup del dia este hecho
/srv/scripts/backup-all.sh

# 2. Reiniciar
reboot

# 3. Despues (esperar ~1 min a que vuelva el SSH)
uname -r                                    # tiene que ser el kernel nuevo
docker ps --format '{{.Names}}\t{{.Status}}' | sort
ls /var/run/reboot-required 2>/dev/null || echo "sin reinicio pendiente"

for u in app.frodosoft.com.ar/VanesaRodriguez/ kinetic.frodosoft.com.ar/VanesaRodriguez/ \
         vetadmin.frodosoft.com.ar/ monitoreos.frodosoft.com.ar/ www.frodosoft.com.ar/; do
  printf '%-45s %s\n' "$u" "$(curl -s -o /dev/null -w '%{http_code}' "https://$u")"
done
```

Todas las apps tienen que volver a `200`. Si alguna no vuelve, el contenedor está ahí: `docker logs <nombre>`.

### Los contenedores NO se actualizan solos

🔴 **`image: loquesea:latest` no significa "siempre la última".** Docker usa la imagen que ya tiene en caché y no vuelve a consultar el registro. Un contenedor con `:latest` puede llevar meses con la misma versión.

```bash
cd /srv/docker/<stack>
docker compose pull          # stacks con "image:" (mail, evolution, portainer...)
docker compose build --pull  # stacks con "build:" (las apps propias)
docker compose up -d
```

Si `docker compose pull` dice **"Skipped - No image to be pulled"**, es un stack con `build:`: ahí va la segunda forma.

### CVE-2026-98432 — el caso que motivó todo esto (30/10/2026)

Hostinger avisó por mail de una vulnerabilidad **crítica (CVSS 9.8, prioridad "High" en Ubuntu)**: un *use-after-free* en el manejo IPv4 del kernel, en el camino del handshake TCP. Un socket hijo puede liberarse mientras otra CPU todavía lee sus opciones IP para armar el SYNACK. Permite ejecución remota de código.

| | |
|---|---|
| Afecta | Linux desde 4.4 (2016). Casi todas las distribuciones |
| Ubuntu 24.04 (este VPS) | **Sin fix liberado** al 30/10: el tracker dice *"Vulnerable, work in progress in 6.8.0-149.149"* |
| Debian | Ya corregido (6.1.190-1 / 6.12.113-1) |
| Mitigación | Hostinger bloquea el tráfico necesario para explotarlo a nivel de su red, para todos sus VPS |
| Acción | **Esperar el kernel de Ubuntu**, instalarlo y reiniciar |

Dos cosas que conviene entender para no sobrerreaccionar ni subestimarlo:

- **La superficie acá está acotada a los puertos abiertos.** El código vulnerable corre al procesar un SYN entrante; un paquete que UFW descarta en `INPUT` nunca llega ahí. En este VPS eso es `22`, `80` y `443`, más lo que Docker publique en `0.0.0.0` — hoy, nada (ver sección 6).
- **No conviene improvisar una regla de firewall propia.** Circulan recetas de `nftables` para descartar paquetes con opciones IP. Una regla mal escrita en un servidor al que solo se entra por SSH se paga caro, y Hostinger ya aplicó la mitigación aguas arriba. El rédito no justifica el riesgo.

**Ubuntu Pro es gratis para uso personal hasta 5 máquinas** e incluye *Livepatch*, que aplica los parches críticos del kernel **sin reiniciar**. Para un VPS con apps de clientes es la diferencia entre coordinar una ventana de corte y no tener que hacerlo. El cliente ya está instalado (`ubuntu-pro-client`); se activa con `pro attach <token>` desde ubuntu.com/pro.

Seguimiento del estado: <https://ubuntu.com/security/CVE-2026-98432>

## 7. Pendientes generales del VPS

- 🔴 **CVE-2026-98432**: instalar el kernel corregido de Ubuntu y **reiniciar**, cuando Canonical lo libere — ver sección 6b. Mitigado aguas arriba por Hostinger mientras tanto.
- Endurecer acceso SSH (clave, sin password, fail2ban) — configs escritos y validados, **falta desplegarlos**: ver [`seguridad.md`](seguridad.md) sección 3. ⚠️ Cambia cómo se conecta el cliente SFTP (sección 5).
- Poner Cloudflare Access delante de las herramientas admin — ahora es el **único** pendiente que cubre el acceso root por web, porque Portainer monta el socket de Docker: ver [`seguridad.md`](seguridad.md) sección 2b.
- Evaluar *Ubuntu Pro* (gratis hasta 5 máquinas) por *Livepatch*: parches de kernel sin reiniciar — ver sección 6b.
- Restringir Nginx a los rangos de Cloudflare — ver [`seguridad.md`](seguridad.md) sección 4. ⚠️ Exceptuar el puerto 25 si se despliega el correo.
- Prueba de restore real desde un backup (nunca se hizo) — ver [`backups.md`](backups.md) sección 12.
- Activar los snapshots de Hostinger para poder restaurar la máquina entera — ver [`backups.md`](backups.md) sección 10.
- Limpiar imágenes Docker viejas (~3 GB) — `docker image prune -a`, con los contenedores levantados.
- Desplegar el servidor de correo propio (poste.io) — ver [`correo.md`](correo.md).

## 8. Cómo desplegar las herramientas de este repo en el VPS

Este repo (`Infra-Notes-VPS-Hostinger`) es la fuente de verdad de los `docker-compose.yml` de las herramientas del VPS (Portainer, CloudBeaver, relay SMTP, Evolution API). Clonarlo en el servidor y levantar cada herramienta desde ahí, en vez de recrear los archivos a mano:

```bash
git clone https://github.com/JP-Rev/Infra-Notes-VPS-Hostinger /srv/infra-notes
cd /srv/infra-notes/vps/portainer && docker compose up -d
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

⚠️ Corre desde el clon de este repo, igual que Portainer, y **no**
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
