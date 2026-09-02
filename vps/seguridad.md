# Seguridad del VPS — HTTPS y endurecimiento

Documento de trabajo. Se va completando por pasos; cada uno es independiente y verificable por separado.

## 0. Punto de partida: qué había y qué faltaba

**Las apps ya servían HTTPS a los usuarios** — `app.frodosoft.com.ar`, `kinetic.` y `vetadmin.` tienen certificado válido de Cloudflare desde el 17/08. Lo que faltaba era el otro tramo:

```
Navegador  ──HTTPS✅──▶  Cloudflare  ──HTTP❌ (texto plano)──▶  VPS (Nginx :80)
```

Ese modo se llama **Flexible**. El tramo Cloudflare→origen viaja sin cifrar por Internet. Además había una puerta que **salteaba Cloudflare entero**: el sitio catch-all servía la app a cualquiera que entrara por la IP pelada, sin WAF, sin rate limiting y sin cifrado.

Objetivo:

```
Navegador  ──HTTPS──▶  Cloudflare  ──HTTPS──▶  VPS (Nginx :443)
```

## 1. HTTPS de punta a punta (Cloudflare → origen)

### 1.1 Por qué certificado Origin de Cloudflare y no Let's Encrypt

| | Cloudflare Origin CA | Let's Encrypt |
|---|---|---|
| Validez | **15 años** | 90 días, hay que renovar |
| Renovación | ninguna | cron + certbot, otra cosa que puede fallar de noche |
| Lo valida | solo Cloudflare | cualquier navegador |
| Requiere | nada | puerto 80 abierto o desafío DNS |

Como **todo el tráfico público entra por Cloudflare** (nube naranja), que el certificado solo lo reconozca Cloudflare no es una limitación: es exactamente el caso de uso. Y evita el modo de falla clásico de Let's Encrypt, que es la renovación que se rompe sin que nadie mire.

Let's Encrypt tendría sentido si alguna vez se quisiera acceder al origen sin pasar por Cloudflare. Hoy eso es justamente lo que se está cerrando.

### 1.2 Emitir el certificado

En el panel de Cloudflare, dominio `frodosoft.com.ar`:

**SSL/TLS → Origin Server → Create Certificate**

- Private key type: **RSA (2048)**
- Hostnames: `frodosoft.com.ar` y `*.frodosoft.com.ar` (el wildcard cubre todos los subdominios, actuales y futuros — con uno alcanza para las tres apps y para las herramientas admin del paso 2)
- Validity: **15 years**

🔴 **La clave privada se muestra UNA sola vez, al crearla.** Si cerrás la ventana sin copiarla, hay que emitir un certificado nuevo. Copiá las dos cajas de texto antes de seguir.

### 1.3 Instalarlo en el VPS

```bash
mkdir -p /etc/ssl/cloudflare
chmod 700 /etc/ssl/cloudflare

nano /etc/ssl/cloudflare/frodosoft.com.ar.pem
# pegar el bloque "Origin Certificate" completo, incluidas las lineas
# -----BEGIN CERTIFICATE----- y -----END CERTIFICATE-----

nano /etc/ssl/cloudflare/frodosoft.com.ar.key
# pegar el bloque "Private Key" completo

chmod 600 /etc/ssl/cloudflare/*
```

Verificar que el par coincide antes de tocar Nginx — si no coinciden, Nginx no arranca:

```bash
openssl x509 -noout -modulus -in /etc/ssl/cloudflare/frodosoft.com.ar.pem | openssl md5
openssl rsa  -noout -modulus -in /etc/ssl/cloudflare/frodosoft.com.ar.key | openssl md5
# los dos hashes tienen que ser IDENTICOS
```

### 1.4 Desplegar los sitios de Nginx

```bash
cd /srv/infra-notes && git pull origin main

mkdir -p /etc/nginx/snippets
cp nginx/snippets/ssl-origen.conf /etc/nginx/snippets/ssl-origen.conf

cp nginx/app-frodosoft.conf        /etc/nginx/sites-available/app-frodosoft
cp nginx/kinetic-frodosoft.conf    /etc/nginx/sites-available/kinetic-frodosoft
cp nginx/vetadmin-frodosoft.conf   /etc/nginx/sites-available/vetadmin-frodosoft
cp nginx/facturacion-web-catchall.conf /etc/nginx/sites-available/facturacion-web

nginx -t && systemctl reload nginx
```

Si `nginx -t` falla, **no recarga** y el sitio sigue andando con la configuración vieja. El error más probable es que falte el certificado o que el par no coincida.

### 1.5 Probar el origen ANTES de cambiar Cloudflare

Este orden importa: si se cambia Cloudflare a "Full (strict)" antes de que el origen tenga el certificado andando, el sitio devuelve **error 526** hasta que se arregle.

```bash
# El origen responde por HTTPS con el certificado nuevo:
curl -kI --resolve app.frodosoft.com.ar:443:127.0.0.1 https://app.frodosoft.com.ar/VanesaRodriguez/

# Quien es el emisor del certificado (tiene que decir Cloudflare Origin CA):
openssl s_client -connect 127.0.0.1:443 -servername app.frodosoft.com.ar </dev/null 2>/dev/null \
  | openssl x509 -noout -issuer -subject -dates
```

El `-k` es necesario y esperado: el certificado Origin no lo valida `curl`, solo Cloudflare.

### 1.6 Recién ahora, cambiar Cloudflare

**SSL/TLS → Overview → Full (strict)**

Y en **SSL/TLS → Edge Certificates**, activar:

- **Always Use HTTPS** — redirige HTTP a HTTPS en el borde, antes de llegar al VPS.
- **Minimum TLS Version: 1.2**
- **HSTS (Strict Transport Security)** — activarlo *después* de confirmar que todo anda por HTTPS. Le dice al navegador que no vuelva a intentar HTTP nunca más para este dominio, y eso **no se puede deshacer rápido** si algo queda roto: los navegadores recuerdan la cabecera por el tiempo que diga `max-age`.

### 1.7 Verificar de punta a punta

```bash
curl -sI https://app.frodosoft.com.ar/VanesaRodriguez/ | head -1
curl -sI https://kinetic.frodosoft.com.ar/VanesaRodriguez/ | head -1
curl -sI https://vetadmin.frodosoft.com.ar/ | head -1

# HTTP tiene que redirigir, no servir:
curl -sI http://app.frodosoft.com.ar/VanesaRodriguez/ | head -1

# La IP pelada ya no tiene que servir la app:
curl -s --max-time 5 http://179.198.127.11/ ; echo "codigo: $?"
# esperado: sin respuesta (exit 52), la conexion se cierra
```

Y en el navegador, entrar a cada app y confirmar que se puede operar normalmente (login, listados, emitir un comprobante de prueba).

### 1.8 El catch-all quedó cerrado

Antes, `server_name _;` servía Facturacion-Web a cualquiera que entrara por la IP. Eso **anulaba en la práctica el HTTPS de `app.frodosoft.com.ar`**: la misma app quedaba disponible sin cifrar por otra puerta, salteándose Cloudflare.

Ahora devuelve `444` (cierra la conexión sin responder), tanto en 80 como en 443. Frente a un escaneo automatizado es mejor que un 403 porque no confirma que haya algo escuchando.

Si algo dependía de ese acceso por IP, la configuración anterior quedó comentada al final de `nginx/facturacion-web-catchall.conf` — es un edit para revertir.

### 1.9 Si algo sale mal

| Síntoma | Causa | Qué hacer |
|---|---|---|
| Error **526** en el navegador | Cloudflare en Full (strict) pero el origen no tiene el certificado bien | Volver Cloudflare a Flexible, arreglar el origen, reintentar |
| Error **522** | Nada escuchando en 443 en el origen | `systemctl status nginx`, `ss -tlnp \| grep 443`, revisar UFW |
| Error **520** en un subdominio nuevo | **No hay ningún `server` block para ese `server_name`**, así que la request cae en el sitio por defecto, que devuelve `444` (cierra sin responder) y Cloudflare no sabe interpretarlo | Falta desplegar el sitio de ese subdominio y recargar Nginx. Verificar con `curl -kI --resolve <sub>.frodosoft.com.ar:443:127.0.0.1 https://<sub>.frodosoft.com.ar/` — si no responde, el block no está cargado |
| `nginx -t` falla al cargar el certificado | El `.pem` y el `.key` no son pareja | Comparar los md5 del punto 1.3 |
| La app carga pero las llamadas a la API fallan | Cookies marcadas `Secure` que antes viajaban por HTTP | Ahora `X-Forwarded-Proto` es `https`, que es lo correcto; revisar logs del `server` |

Vuelta atrás completa: Cloudflare a **Flexible** y `git checkout` de los configs viejos. El certificado puede quedar instalado sin molestar.

### 1.10 Estado de verificación

Los cuatro sitios se probaron contra un **Nginx 1.24.0 real** (la misma versión del VPS) con un certificado de prueba:

- `nginx -t` pasa en los cuatro.
- Los tres subdominios redirigen 80 → 443 con `301`.
- HTTPS negocia **TLS 1.3** y **HTTP/2**.
- Las cuatro cabeceras de seguridad (HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`) llegan en la respuesta.
- El catch-all cierra la conexión tanto por HTTP como por HTTPS con un `Host` desconocido.

⚠️ Se usó `listen 443 ssl http2;` y **no** `http2 on;`: esa forma es de Nginx 1.25.1+ y en el 1.24 del VPS haría fallar `nginx -t`.

## 2. Herramientas de administración

### 2.1 El problema

Portainer (`:8443`), File Browser (`:8081`) y CloudBeaver (`:8979`) se servían por **HTTP plano** con Basic Auth, directo a la IP del VPS, **sin pasar por Cloudflare**:

- 🔴 La contraseña de Basic Auth **viajaba en texto plano en cada request**.
- 🔴 **Portainer controla Docker**, lo que equivale a root en la máquina. File Browser ve todo `/srv`, incluidos certificados ARCA y claves privadas. CloudBeaver tiene lectura/escritura sobre las bases de los tres sistemas.
- Estos puertos **no** se benefician del paso 1: no pasan por Cloudflare.

Era el agujero más grande del VPS, más grave que el tramo Cloudflare→origen.

### 2.2 La solución: un subdominio por herramienta

| Herramienta | Subdominio | Backend (loopback) |
|---|---|---|
| Portainer | `portainer.frodosoft.com.ar` | `https://127.0.0.1:9443` (autofirmado) |
| File Browser | `files.frodosoft.com.ar` | `http://127.0.0.1:8080` |
| CloudBeaver | `db.frodosoft.com.ar` | `http://127.0.0.1:8978` |

Más una cuarta entrada, que es solo una página con los tres links:

| | `tools.frodosoft.com.ar` | página estática, sin proxy |
|---|---|---|

**Por qué un subdominio por herramienta y no `tools.frodosoft.com.ar/portainer/` proxeando a cada una:**

**Portainer no soporta servirse bajo un prefijo de ruta.** Asume estar en la raíz del dominio, así que bajo un prefijo sus assets y llamadas a su API salen apuntando a `/` y la interfaz queda rota. No se arregla desde Nginx: es una limitación de Portainer.

File Browser (`--baseurl`) y CloudBeaver (`rootURI`) sí lo soportarían, pero habría que reconfigurar los dos contenedores y Portainer —justo el más crítico— quedaría afuera igual. El intercambio es malo:

| | 3 subdominios | 1 subdominio + rutas |
|---|---|---|
| Registros DNS | 3 (una vez, dos minutos) | 1 |
| Cambios en contenedores | ninguno | File Browser + CloudBeaver |
| Portainer | anda | **no anda** |

La única puerta de entrada que se quería con esa idea se resuelve más barato con `tools.frodosoft.com.ar`: una página estática con los tres links, cada herramienta sirviéndose en su raíz. Y para Cloudflare Access tampoco hace falta unificar — una sola aplicación de Access puede cubrir varios hostnames.

Se **mantiene la Basic Auth** además del login propio de cada herramienta. No es redundancia inútil: si aparece un bypass de autenticación en Portainer (ya ha pasado), la Basic Auth sigue tapando el agujero.

### 2.3 Mejor todavía: Cloudflare Access

Basic Auth sobre HTTPS es aceptable, pero para herramientas con este nivel de privilegio hay algo bastante mejor y **gratis hasta 50 usuarios**: **Cloudflare Access** (Zero Trust).

La diferencia importante es *dónde* se valida: Access autentica en el borde de Cloudflare, así que **una request no autenticada nunca llega al VPS**. Con Basic Auth, en cambio, cualquiera puede golpear tu Nginx todo el día probando contraseñas.

Se configura en **Zero Trust → Access → Applications**, con una política de "emails permitidos" y login por PIN al correo o cuenta Google. Recomendado para estos tres subdominios; los configs de Nginx no cambian (la Basic Auth queda como segunda capa).

### 2.4 DNS en Cloudflare

Crear tres registros, **todos proxied (nube naranja)**:

| Tipo | Nombre | Contenido | Proxy |
|---|---|---|---|
| CNAME | `portainer` | `frodosoft.com.ar` | Proxied |
| CNAME | `files` | `frodosoft.com.ar` | Proxied |
| CNAME | `db` | `frodosoft.com.ar` | Proxied |
| CNAME | `tools` | `frodosoft.com.ar` | Proxied |

El certificado wildcard del paso 1 (`*.frodosoft.com.ar`) ya los cubre — no hay que emitir nada nuevo.

### 2.5 Rotar credenciales (la vieja está comprometida)

🔴 **La contraseña de Basic Auth viajó en texto claro durante semanas.** Hay que darla por conocida y rotarla, no reutilizarla:

```bash
# Nueva contrasena de Basic Auth (pide la contrasena de forma interactiva)
apt-get install -y apache2-utils
htpasswd -c /etc/nginx/.htpasswd_admin_tools admin
chmod 640 /etc/nginx/.htpasswd_admin_tools
chown root:www-data /etc/nginx/.htpasswd_admin_tools
```

Y también, por el mismo motivo, cambiar:

- La contraseña del **login interno de Portainer** (la de su propia pantalla, distinta de la Basic Auth).
- La del **login interno de File Browser** — confirmar además que no siguen las credenciales por defecto `admin`/`admin`.
- La de **CloudBeaver**.

### 2.6 Desplegar

```bash
cd /srv/infra-notes && git pull origin main

cp nginx/conf.d/websocket.conf /etc/nginx/conf.d/websocket.conf

cp nginx/admin-portainer.conf    /etc/nginx/sites-available/admin-portainer
cp nginx/admin-filebrowser.conf  /etc/nginx/sites-available/admin-filebrowser
cp nginx/admin-cloudbeaver.conf  /etc/nginx/sites-available/admin-cloudbeaver
cp nginx/admin-tools-index.conf  /etc/nginx/sites-available/admin-tools-index

# La pagina indice
mkdir -p /var/www/tools
cp nginx/html/tools-index.html /var/www/tools/index.html

for s in admin-portainer admin-filebrowser admin-cloudbeaver admin-tools-index; do
    ln -sf /etc/nginx/sites-available/$s /etc/nginx/sites-enabled/$s
done

nginx -t && systemctl reload nginx
```

Probar los tres subdominios en el navegador **antes** de cerrar los puertos viejos: entrar a cada uno, pasar la Basic Auth, loguearte en la herramienta, y en Portainer abrir la consola de un contenedor (eso ejercita el WebSocket).

### 2.7 Recién ahora, cerrar el acceso viejo

Con los tres subdominios funcionando:

```bash
# Sacar el sitio viejo que servia por 8443/8081/8979
rm -f /etc/nginx/sites-enabled/admin-tools
nginx -t && systemctl reload nginx

# Cerrar los puertos en el firewall
ufw delete allow 8443
ufw delete allow 8081
ufw delete allow 8979
ufw status numbered
```

Confirmar desde **afuera del VPS** (desde tu PC, no por SSH) que ya no responden:

```bash
curl -m 5 http://179.198.127.11:8443/ ; echo "exit: $?"
curl -m 5 http://179.198.127.11:8081/ ; echo "exit: $?"
curl -m 5 http://179.198.127.11:8979/ ; echo "exit: $?"
```

Los tres tienen que dar timeout (exit 28). Si alguno responde, el puerto sigue abierto.

⚠️ **No cierres los puertos antes de confirmar que los subdominios andan.** Si algo falla en el medio te quedás sin acceso a Portainer justo cuando lo necesitás para diagnosticar. El acceso por SSH sigue siendo la red de contención.

### 2.8 Límite de subida en File Browser

Cloudflare corta las requests de más de **100 MB** en el plan gratuito, así que subir un archivo más grande por File Browser va a fallar con error 413 aunque Nginx lo permita. Para mover archivos grandes al VPS, `scp`/`rsync` directo por SSH.

### 2.9 Estado de verificación

Los tres sitios se probaron contra un **Nginx 1.24.0 real** con backends simulados (incluido uno con HTTPS autofirmado, como Portainer):

- `nginx -t` pasa en los tres.
- Sin credenciales devuelven **401**; con credenciales llegan al backend con **200**.
- Portainer funciona contra un backend **HTTPS autofirmado** (`proxy_ssl_verify off`).
- Los tres redirigen 80 → 443 con `301`.
- **WebSocket verificado**: con `Upgrade: websocket` el backend recibe `Connection: upgrade`; sin él recibe `Connection: close`. Esto último importa — mandar `upgrade` siempre rompe las requests normales con keepalive.
- `X-Forwarded-Proto` llega como `https`.
- `tools.frodosoft.com.ar` sirve la página índice detrás de Basic Auth (401 sin credenciales, 200 con los tres links).

⚠️ Detalle encontrado al probar: **el handshake de WebSocket viaja por HTTP/1.1, no por HTTP/2** (en HTTP/2 las cabeceras `Upgrade`/`Connection` están prohibidas y se descartan). Los navegadores lo hacen así automáticamente, pero si alguna vez probás un WebSocket con `curl`, hay que forzar `--http1.1` o parece que el proxy está mal configurado cuando no lo está.

## 3. SSH — pendiente

- Autenticación solo por clave, `PasswordAuthentication no`.
- `PermitRootLogin prohibit-password`.
- `fail2ban` para cortar los intentos automatizados.

Es el vector de ataque automatizado más común contra un VPS con IP pública.

## 4. Ocultar la IP real — pendiente

- `frodosoft.com.ar` y `www` siguen en "DNS only" (nube gris): exponen la IP del VPS, lo que permite saltear Cloudflare.
- Con la IP conocida, alguien puede pegarle al origen directamente. El paso 1 ya cerró el catch-all, pero la defensa completa es **restringir Nginx a los rangos de IP de Cloudflare** (o activar Authenticated Origin Pulls, donde Cloudflare presenta un certificado de cliente y el origen rechaza a cualquier otro).

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- [`backups.md`](backups.md) — backups (ya desplegados).
- [`../nginx/`](../nginx/) — copia versionada de los sitios.
