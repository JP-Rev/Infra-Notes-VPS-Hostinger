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

## 2. Herramientas de administración — el riesgo más grande que queda

**Pendiente, es el próximo paso.**

Portainer (`:8443`), File Browser (`:8081`) y CloudBeaver (`:8979`) se sirven por **HTTP plano** con Basic Auth, directo a la IP del VPS, sin pasar por Cloudflare. Eso significa que:

- 🔴 La contraseña de Basic Auth **viaja en texto plano en cada request**. Cualquiera en el camino de red la lee.
- 🔴 **Portainer controla Docker**, lo que equivale a root en la máquina. File Browser ve todo `/srv`, incluidos certificados ARCA y claves privadas. CloudBeaver ve las bases de los tres sistemas.
- Estos puertos **no** se benefician del paso 1: no pasan por Cloudflare.

Plan: un subdominio por herramienta (`portainer.`, `files.`, `db.frodosoft.com.ar`) detrás de Cloudflare con el mismo certificado wildcard, y cerrar 8443/8081/8979 en UFW. Se hace por subdominio y no por path porque Portainer y CloudBeaver no se llevan bien con un prefijo de ruta.

Además, **la contraseña de Basic Auth actual hay que considerarla comprometida** (viajó en claro durante semanas) y rotarla, junto con la de Portainer y la de File Browser.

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
