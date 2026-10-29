# Seguridad del VPS — HTTPS y endurecimiento

Documento de trabajo. Se va completando por pasos; cada uno es independiente y verificable por separado.

## Estado al 11/09/2026

| Paso | Estado |
|---|---|
| 1. HTTPS de punta a punta (Cloudflare → origen) | ✅ **Hecho y verificado** — Full (strict), HSTS activo, catch-all cerrado |
| 2. Herramientas admin por subdominio | ✅ **Hecho y verificado** — sitio viejo retirado, puertos cerrados en UFW, contraseña rotada |
| 3. SSH y fail2ban | 📝 Configs escritos y validados — **sin desplegar** |
| Herramientas admin = root | ⚠️ Deliberado, pero hoy detrás de solo una Basic Auth — ver sección 2b |
| `gestionagricola` en HTTP público | ✅ **Cerrado el 21/10** — app retirada y datos archivados, ver sección 2c |
| 4. Ocultar la IP real | 🟡 Apex pasado a Proxied (21/10) — pero `mx` la publica a propósito, así que el objetivo cambió: ver sección 4 |

**Los pasos 1 y 2 están cerrados.** UFW quedó con `22`, `80` y `443` únicamente (verificado el 11/09), el sitio `admin-tools` retirado y nada escuchando en `8443`/`8081`/`8979`.

Lo que sigue —SSH y ocultar la IP— **no es urgente**: son endurecimientos sobre una base que ya está sana, no agujeros abiertos.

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
- **HSTS (Strict Transport Security)** — ✅ **activado el 31/08**. Le dice al navegador que no vuelva a intentar HTTP nunca más para este dominio, y eso **no se puede deshacer rápido** si algo queda roto: los navegadores recuerdan la cabecera por el tiempo que diga `max-age`. Por eso se activó al final, con todo lo demás ya funcionando.

Decisiones tomadas en el panel de HSTS, y por qué:

| Opción | Elegido | Motivo |
|---|---|---|
| Max Age | el mínimo | Si algo queda mal, el daño dura lo que diga el `max-age` y no se arregla desde Cloudflare: cada navegador que ya visitó el sitio mantiene la regla vieja hasta que expire. Subirlo a 6 meses o 1 año una vez que esté rodado. |
| `includeSubDomains` | ❌ No | Aplicaría a subdominios que todavía no existen. Si durante un trabajo futuro alguno queda a medias en HTTP, se vuelve inaccesible desde tu propio navegador. Reevaluar cuando el esquema esté estable. |
| Preload | ❌ No | No es un ajuste de Cloudflare: es pedir entrar a una lista compilada dentro del código de los navegadores. Salir lleva meses y depende del ciclo de releases de Chrome, Firefox y Safari. **No hay botón de deshacer.** |
| No-Sniff | ✅ Sí | Inofensivo; Nginx ya la manda y duplicarla no rompe nada. |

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
| ~~File Browser~~ | ~~`files.frodosoft.com.ar`~~ | ~~`http://127.0.0.1:8080`~~ — retirado el 29/10, ver sección 2b |
| CloudBeaver | `db.frodosoft.com.ar` | `http://127.0.0.1:8978` |

Más una entrada que es solo una página con los links:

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

Se configura en **Zero Trust → Access → Applications**, con una política de "emails permitidos" y login por PIN al correo o cuenta Google. Los configs de Nginx no cambian (la Basic Auth queda como segunda capa).

**Además resuelve una molestia real de UX.** Los navegadores guardan las credenciales Basic Auth **por origen**, no por realm — así que aunque los cuatro subdominios usen la misma contraseña y el mismo realm, te la piden **cuatro veces**: una en `tools.`, otra en `portainer.`, otra en `files.` y otra en `db.`. Una sola aplicación de Access puede cubrir los cuatro hostnames con un único login.

Es de las pocas mejoras que dan más seguridad y **menos** fricción al mismo tiempo.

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
- La del **login interno de cada herramienta** (Portainer, CloudBeaver) — confirmar además que ninguna sigue con credenciales por defecto.
- La de **CloudBeaver**.

### 2.6 Desplegar

```bash
cd /srv/infra-notes && git pull origin main

cp nginx/conf.d/websocket.conf /etc/nginx/conf.d/websocket.conf

cp nginx/admin-portainer.conf    /etc/nginx/sites-available/admin-portainer
cp nginx/admin-cloudbeaver.conf  /etc/nginx/sites-available/admin-cloudbeaver
cp nginx/admin-tools-index.conf  /etc/nginx/sites-available/admin-tools-index

# La pagina indice
mkdir -p /var/www/tools
cp nginx/html/tools-index.html /var/www/tools/index.html

for s in admin-portainer admin-cloudbeaver admin-tools-index; do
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

### 2.8 Límite de subida por Cloudflare

Cloudflare corta las requests de más de **100 MB** en el plan gratuito, así que cualquier subida más grande a través de un subdominio proxied falla con error 413 aunque Nginx lo permita. Para mover archivos grandes al VPS, `scp`/`rsync`/SFTP directo por SSH, que no pasa por Cloudflare. (Esto motivaba la advertencia sobre File Browser, retirado el 29/10, pero sigue valiendo para CloudBeaver y para el webmail.)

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

## 3. SSH y fail2ban

SSH con autenticación por contraseña, en el puerto 22 y con IP pública, recibe intentos de login automatizados de forma constante. Es el vector de ataque más común contra un VPS, y el único que hoy sigue abierto de par en par.

Archivos: [`ssh/99-hardening.conf`](ssh/99-hardening.conf) y [`fail2ban/jail.local`](fail2ban/jail.local).

### 3.1 🔴 Antes que nada: el riesgo es quedarte afuera

Deshabilitar la contraseña **sin tener una clave que funcione** deja el VPS inaccesible por SSH. El orden de abajo está pensado para que eso no pueda pasar: se prueba la clave **antes** de sacar la contraseña, y siempre con una sesión de rescate abierta.

Red de contención si algo sale mal igual: **Hostinger tiene una consola de navegador** en su panel (Browser terminal / VNC), que no pasa por SSH. Confirmá que sabés dónde está **antes** de empezar.

### 3.2 Crear la clave (en tu PC, no en el VPS)

Si ya tenés una clave que usás para el VPS, saltá a 3.3.

```powershell
# En PowerShell de Windows
ssh-keygen -t ed25519 -C "juanpablo-vps"
# Enter para aceptar la ruta por defecto (C:\Users\<vos>\.ssh\id_ed25519)
# Poner una passphrase: si te roban la notebook, la clave sola no alcanza
```

**La clave privada (`id_ed25519`, sin extensión) no sale nunca de tu PC.** Lo que se copia al servidor es la pública (`id_ed25519.pub`).

### 3.3 Instalar la clave pública en el VPS

`ssh-copy-id` no existe en Windows, así que se hace a mano:

```powershell
# En PowerShell, muestra la clave publica
type $env:USERPROFILE\.ssh\id_ed25519.pub
```

Copiá esa línea (empieza con `ssh-ed25519 AAAA...`) y en el VPS:

```bash
mkdir -p /root/.ssh && chmod 700 /root/.ssh
nano /root/.ssh/authorized_keys
# pegar la linea completa, en una sola linea
chmod 600 /root/.ssh/authorized_keys
```

### 3.4 Probar la clave SIN cerrar la sesión actual

Este es **el paso que no se saltea**. Dejá abierta la sesión SSH que ya tenés y abrí una **segunda ventana**.

La prueba definitiva es forzar al cliente a usar **solo** clave, que es justo lo que el servidor va a exigir después. Simula el estado final sin haber cambiado nada en el servidor:

```powershell
ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no root@179.198.127.11
```

- **Entra** → la autenticación por clave funciona. El endurecimiento no va a cambiar nada en el día a día; se puede aplicar tranquilo.
- **`Permission denied (publickey)`** → hoy estás entrando por contraseña. **No sigas**: revisá el contenido de `/root/.ssh/authorized_keys` y los permisos (`700` la carpeta, `600` el archivo).

Es mejor prueba que mirar si pide contraseña, porque una clave *con passphrase* muestra un prompt parecido y se presta a confusión.

💡 Que haya claves en `authorized_keys` **no prueba** que se estén usando: pueden convivir con la autenticación por contraseña habilitada, sin efecto. Por eso la prueba es intentar conectarse, no leer el archivo.

### 3.5 Aplicar el endurecimiento

Recién con la clave funcionando, y con la sesión de rescate todavía abierta:

```bash
cd /srv/infra-notes && git pull origin main
cp vps/ssh/99-hardening.conf /etc/ssh/sshd_config.d/99-hardening.conf

# Validar ANTES de recargar. Si falla, no recargues.
sshd -t

# Ver que valores quedan efectivamente aplicados
sshd -T | grep -iE "^(passwordauthentication|permitrootlogin|pubkeyauthentication|maxauthtries)"

systemctl reload ssh
```

`sshd -T` tiene que mostrar `passwordauthentication no` y `permitrootlogin without-password` (es el nombre interno de `prohibit-password`).

Ahora abrí una **tercera** ventana y entrá de nuevo. Si entra, cerrá recién ahí las anteriores.

### 3.6 fail2ban

```bash
apt-get install -y fail2ban
cp /srv/infra-notes/vps/fail2ban/jail.local /etc/fail2ban/jail.local

fail2ban-client -t          # validar antes de arrancar
systemctl enable --now fail2ban
fail2ban-client status sshd
```

Configuración: 5 fallos en 10 minutos → 1 hora de baneo, y **el baneo se duplica** con cada reincidencia hasta una semana. Así un escaneo insistente se va apagando solo, mientras que un error propio se perdona rápido.

Comandos útiles:

```bash
fail2ban-client status sshd              # cuantas IPs baneadas
fail2ban-client set sshd unbanip 1.2.3.4 # desbanear (si te baneaste vos)
```

💡 Si tenés IP fija en casa o la oficina, agregala a `ignoreip` en `jail.local`: es la red de contención contra banearte a vos mismo.

### 3.7 Dos decisiones que conviene entender

**Se lee del journal, no de `/var/log/auth.log`.** Ubuntu 24.04 no garantiza ese archivo (el logging va a journald). Con el backend de archivo, fail2ban arranca sin error, no ve nada y **no banea nunca** — falla en silencio, que es lo peor que le puede pasar a algo así. Por eso `backend = systemd`.

**No hay jaulas para Nginx, a propósito.** 🔴 Todo el tráfico HTTP entra por Cloudflare, así que en los logs de Nginx el cliente es **siempre una IP de Cloudflare**, no la del visitante real. Una jaula de Nginx no banearía al atacante: banearía a Cloudflare, y con eso al VPS entero para todo el mundo. Para poder tenerlas hay que restaurar antes la IP real del visitante (`set_real_ip_from` con los rangos de Cloudflare), que es parte del paso 4.

**Se deja `AllowTcpForwarding yes`** aunque endurecer suele implicar apagarlo: es lo que permite el acceso de emergencia a las herramientas admin por túnel (`ssh -L`), que es la red de contención si se rompen los subdominios.

### 3.8 Estado de verificación

Probado contra **OpenSSH 9.6p1** y **fail2ban 1.0.2** (las versiones de Ubuntu 24.04):

- `sshd -t` pasa con el drop-in aplicado, y `sshd -T` confirma los valores efectivos: `passwordauthentication no`, `permitrootlogin without-password`, `maxauthtries 3`, `logingracetime 20`, `x11forwarding no`, `allowtcpforwarding yes`.
- `fail2ban-client -t` valida la configuración; la jaula `sshd` queda habilitada leyendo del journal (`_SYSTEMD_UNIT=sshd.service`) con `bantime` incremental y acción `ufw`.
- El filtro se probó con líneas de log reales: **matchea los intentos fallidos e ignora el login exitoso por clave pública** (3 de 4 líneas, la buena descartada).

⚠️ El drop-in va en `/etc/ssh/sshd_config.d/` en vez de editar `sshd_config`: ese directorio se incluye en la **primera línea** del archivo principal, y sshd usa el **primer** valor que encuentra para cada opción. O sea que lo del drop-in gana, sin tener que modificar el archivo del sistema (que además se pisa en cada actualización).

## 2b. Las herramientas admin equivalen a root, y eso es deliberado

### Qué se encontró el 21/10 y qué no

File Browser montaba `/` (la raíz del sistema) en `/srv`, no `/srv:/srv`, y corría como `user: "0:0"`:

```bash
docker exec filebrowser ls /srv
# bin boot dev etc home lib ... root srv storage sys tmp usr var
```

Al descubrirlo pareció una deriva entre el repo y la máquina, porque el `docker-compose.yml` versionado decía `/srv:/srv`. **No lo era.** El archivo en el VPS tenía la decisión escrita en su encabezado, fechada el **13/08/2026**: acceso al filesystem completo, a propósito, para poder administrar todo el servidor desde el navegador. Lo que faltó fue commitearlo, así que el repo quedó con una versión anterior. Ya está reconciliado.

Vale dejarlo claro para que una auditoría futura no lo vuelva a tratar como un bug: **el montaje de `/` es intencional.** Lo mismo Portainer con el socket de Docker — desde su interfaz, crear un contenedor que monte `/` es cuestión de un formulario.

### Lo que sí había que mirar

Las dos herramientas equivalían a root. Lo que cambió desde agosto no fue su alcance sino **la puerta**: cuando se tomó la decisión, se entraba por túnel SSH o por el puerto 8081. Desde el 11/09 están en subdominios públicos, y lo único que las separa de Internet es **una contraseña de Basic Auth**.

Lo que esa contraseña protege:

| Qué | Por qué importa |
|---|---|
| `/root/.config/rclone/rclone.conf` | La contraseña del crypt: **descifra todos los backups de OneDrive** |
| `/root/.ssh/` | Claves privadas. Y con escritura, agregar una `authorized_key` es root en la máquina |
| `/srv/docker/*/.env` | `JWT_SECRET` de cada app, credenciales de Mailgun |
| `/etc/shadow`, `/etc/nginx/.htpasswd_admin_tools` | Hashes de contraseñas |

El renglón de rclone es el que más pesa, y conviene verlo de frente: **el mismo acceso que compromete el servidor compromete las copias de seguridad.** Un backup sirve de plan B cuando sobrevive al desastre del que te protege; si una sola contraseña abre las dos cosas, deja de ser independiente.

🔴 **La mitigación que no obliga a resignar el alcance es Cloudflare Access delante de los subdominios admin** (ya figuraba como pendiente en la sección 2). Agrega un factor real —login con Google o código por mail— sin tocar nada de la comodidad de administrar desde el navegador. Sigue siendo el cambio de mayor efecto por menor esfuerzo que queda en este documento, **ahora sobre Portainer**, que es el que quedó.

### ✅ Resuelto para File Browser: se retiró (29/10/2026)

En vez de blindarlo, se sacó. El propio programa avisaba en cada arranque que el proyecto está archivado desde el **01/09/2026**, sin más releases ni parches, y que hay **vulnerabilidades ya publicadas que no se van a arreglar**. Para la herramienta con más acceso del VPS, ese problema solo crece con el tiempo.

Lo que decidió el caso fue la evidencia, no el argumento: estuvo **apagado una semana sin que nadie lo extrañara**. Y lo que daba —un explorador de archivos gráfico sobre el servidor— ya lo da **SFTP sobre el SSH que existe**, con la misma credencial y sin nada escuchando de más. Ver [`servidor-base.md`](servidor-base.md) sección 5.

Con eso, `rclone.conf` y `/root/.ssh/` dejan de estar detrás de una contraseña de formulario web: vuelven a estar detrás de SSH, que es donde corresponde.

🔴 **Portainer sigue igual de expuesto.** Monta el socket de Docker, así que desde su interfaz crear un contenedor que monte `/` es cuestión de un formulario — el alcance es el mismo que tenía File Browser, por otro camino. Retirar uno no resuelve el otro: Cloudflare Access sigue pendiente, y ahora es el único ítem que cubre este riesgo.

### Lo que este episodio deja como método

Dos cosas que se confirmaron buscando otra:

1. **La documentación no es evidencia de lo que está corriendo.** `docker inspect` sí. La auditoría de montajes de [`backups.md`](backups.md) sección 13 sirve igual para seguridad que para backups.
2. **El árbol de trabajo del VPS puede tener cambios sin commitear.** `/srv/infra-notes` es un clon real donde se edita; el 21/10 tenía dos compose modificados y un `.env` sin ignorar. Antes de dar por cierto un archivo del repo, conviene un `git status` en el servidor.

## 2c. ✅ `gestionagricola` servida en HTTP plano a Internet — cerrado (21/10/2026)

Encontrada en la auditoría de montajes. La app **Gestión Agrícola** (Compañía Agrícola Rivara) publicaba `0.0.0.0:1008->80/tcp`: fuera de Nginx, fuera de Cloudflare, **sin HTTPS**. Usuario, contraseña y cookie de sesión viajaban en texto plano. Heredó el `1008` de la intranet Rivara, donde era una red privada y tenía sentido; en Internet, no.

**Resuelto retirándola**, no migrándola: había quedado corriendo tras la migración de septiembre, cuando Monitoreos la reemplazó, y nadie la usaba. Los datos quedaron archivados y verificados en OneDrive antes de borrar — el procedimiento completo está en [`backups.md`](backups.md) sección 13.

Tres cosas que este caso deja como aprendizaje, y que valen más que el arreglo:

- **UFW no la protegía ni podía.** Solo permite 22/80/443, pero Docker publica sus puertos escribiendo iptables por fuera de las cadenas de UFW — ver [`servidor-base.md`](servidor-base.md) sección 6. En este VPS, lo que decide si un puerto está expuesto es el `ports:` del compose.
- **No estaba documentada en ningún lado**, así que ninguna revisión basada en estos documentos la habría encontrado nunca. La auditoría tuvo que partir de `docker inspect`.
- **Nadie la apagó al migrar.** Reemplazar una app no es solo levantar la nueva; la vieja sigue corriendo, escuchando y acumulando datos sin que nadie la mire. Vale agregarlo a cualquier migración futura: dar de baja explícitamente lo que quedó atrás.

### Qué revisar al sumar una app al VPS

Esta auditoría conviene repetirla cada vez, porque las tres fallas de arriba habrían aparecido el primer día:

```bash
# 1. Que esta realmente expuesto (no alcanza con "ufw status")
ss -tlnp | grep -v '127.0.0.1\|\[::1\]'

# 2. Donde persiste sus datos cada contenedor
for c in $(docker ps --format '{{.Names}}'); do
  printf '\n== %s\n' "$c"
  docker inspect "$c" --format '{{range .Mounts}}   {{.Type}}  {{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'
done

# 3. Que el checkout del repo en el VPS no tenga cambios sin subir
cd /srv/infra-notes && git status --short
```

## 4. Ocultar la IP real — replanteado

✅ **El apex `frodosoft.com.ar` y `www` pasaron a Proxied el 21/10.** Eran los últimos nombres web en gris. Queda registrado el porqué, abajo.

⚠️ Pero la IP **sigue publicada**, ahora por `mx.frodosoft.com.ar`, que está en DNS only desde el 21/10. Ese **es a propósito y no tiene vuelta**: el MX tiene que resolver al VPS porque Cloudflare no proxea SMTP (ver [`correo.md`](correo.md) sección 2). O sea que este paso ya no puede completarse por DNS — la IP es averiguable, punto.

Lo que queda, entonces, no es esconder la IP sino **que no sirva de nada conocerla**: el paso 1 cerró el catch-all, y la defensa completa es **restringir Nginx a los rangos de IP de Cloudflare** (o activar Authenticated Origin Pulls, donde Cloudflare presenta un certificado de cliente y el origen rechaza a cualquier otro).

🔴 Si se hace, hay que **exceptuar el puerto 25**: el correo entrante llega de servidores de todo el mundo, no de Cloudflare. Una regla que filtre todo lo que no sea Cloudflare dejaría al VPS sin recibir correo, y el síntoma sería "no me llegan los mails", difícil de asociar con un cambio en el firewall.

### Por qué el apex no podía quedarse en gris

Hasta el 21/10 `frodosoft.com.ar` no servía nada: caía en el `default_server` que hace `return 444`, así que el gris era solo exposición de IP. Con la landing de `FrodoSoft-Branding` apuntada ahí, dejaba de ser teórico:

**El certificado Origin de Cloudflare lo firma una CA que ningún navegador conoce.** Sirve únicamente para el tramo Cloudflare → VPS. Con el apex en gris, el navegador del visitante hablaba directo con Nginx, recibía ese certificado y mostraba la pantalla roja de "conexión no privada" a pantalla completa. La landing habría quedado inusable por HTTPS.

Dos cosas que conviene no olvidar:

- **No borrar el registro `A` del apex.** Es el ancla de todos los CNAME de los subdominios (`app`, `kinetic`, `vetadmin`, `monitoreos`, `files`, `db`, `portainer`, `tools`). Cambiarle la nube es seguro; borrarlo tira todo abajo.
- **El certificado Origin ya cubre el apex**: se emitió para `frodosoft.com.ar` **y** `*.frodosoft.com.ar` (sección 1). No hay que reemitir nada cuando se despliegue la landing.

✅ **La landing quedó desplegada el 21/10** (sitio `landing-frodosoft`, ver [`../proyectos/landing.md`](../proyectos/landing.md)), así que el apex ya no da el 520 de Cloudflare que daba sin `server` block. Verificado desde afuera: `https://www.frodosoft.com.ar/` → `200` con `server: cloudflare`, y `https://frodosoft.com.ar/` → `301` a `https://www.frodosoft.com.ar/`. `nslookup` de los dos devuelve IPs de Cloudflare (104.21.x / 172.67.x), no la del VPS.

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- [`backups.md`](backups.md) — backups (ya desplegados).
- [`../nginx/`](../nginx/) — copia versionada de los sitios.
