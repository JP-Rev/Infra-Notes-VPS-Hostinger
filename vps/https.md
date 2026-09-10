# HTTPS — cómo se sirve

Estado al 10 de septiembre de 2026. Reemplaza el plan original de Let's
Encrypt + certbot que quedó escrito en
[`../proyectos/facturacion-web-pendientes.md`](../proyectos/facturacion-web-pendientes.md)
§1: **no se usa certbot**.

## 1. El esquema

```
Browser ──HTTPS (cert de Cloudflare)──► Cloudflare ──HTTPS (cert de origen)──► Nginx del VPS ──HTTP──► contenedor
```

El DNS está en Cloudflare y todos los subdominios son **`CNAME` a
`frodosoft.com.ar`, proxied** (nube naranja): `files`, `kinetic`, `monitoreos`,
`portainer`, `tools`, `vetadmin`. Cloudflare termina el HTTPS que ve el
navegador y vuelve a cifrar hacia el origen.

**La nube tiene que quedar naranja.** Con la nube gris el navegador llega
directo al VPS, y el certificado de origen no lo valida ningún navegador: el
sitio sale con advertencia.

## 2. El certificado de origen

Es un **Cloudflare Origin Certificate**: lo emite Cloudflare, dura 15 años y
solo Cloudflare lo reconoce. Eso alcanza porque todo el tráfico público entra
por Cloudflare. A cambio **no hay nada que renovar** ni que exponer el puerto 80
para validaciones tipo Let's Encrypt.

Es **wildcard** (`frodosoft.com.ar` y `*.frodosoft.com.ar`), así que un
subdominio nuevo no necesita emitir ni copiar nada.

| Archivo | Ruta |
|---|---|
| Certificado | `/etc/ssl/cloudflare/frodosoft.com.ar.pem` |
| Clave privada | `/etc/ssl/cloudflare/frodosoft.com.ar.key` |

⚠️ La clave privada **no va a ningún repositorio**.

## 3. El snippet compartido

`/etc/nginx/snippets/ssl-origen.conf` tiene la configuración TLS que incluyen
todos los sitios:

```nginx
include snippets/ssl-origen.conf;
```

Qué trae: las dos rutas del certificado, `ssl_protocols TLSv1.2 TLSv1.3`, la
lista de ciphers, caché de sesión, y las cabeceras de seguridad
(`Strict-Transport-Security`, `X-Content-Type-Options`, `X-Frame-Options`,
`Referrer-Policy`).

Sin OCSP stapling **a propósito**: los certificados Origin de Cloudflare no
tienen responder OCSP y activarlo solo llena el log de errores.

## 4. El molde de un sitio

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

`client_max_body_size` se ajusta por app según lo que suba: Monitoreos usa 100M
porque manda hasta 8 fotos de 12 MB en un solo POST.

## 5. Agregar un subdominio nuevo

1. En Cloudflare, `CNAME` del subdominio a `frodosoft.com.ar`, **proxied**.
2. `dig +short SUBDOMINIO.frodosoft.com.ar` → tiene que devolver IPs de
   Cloudflare (104.x / 172.6x), **no** la del VPS.
3. Copiar el molde de §4 a `/etc/nginx/sites-available/<nombre>`, enlazarlo en
   `sites-enabled/`, `nginx -t && systemctl reload nginx`.
4. `curl -sI https://SUBDOMINIO.frodosoft.com.ar` → 200, y
   `curl -sI http://...` → 301.

`nginx -t` **antes** del reload: con la sintaxis mal, el reload deja sin
recargar el proxy de todas las apps.

## 6. Pendiente de verificar

- El modo SSL/TLS del panel de Cloudflare debería ser **Full (strict)**, que es
  el que corresponde con un certificado de origen. Confirmarlo en el panel; si
  quedó en *Flexible*, el tramo Cloudflare→VPS iría por HTTP en claro y la
  configuración de §3 no se estaría usando.
- El comentario de `/etc/nginx/sites-available/vetadmin-frodosoft` todavía dice
  «modo Flexible, escucha solo :80», lo que contradice su propio bloque `443`.
  Está desactualizado — conviene corregirlo en el repo de esa app.
