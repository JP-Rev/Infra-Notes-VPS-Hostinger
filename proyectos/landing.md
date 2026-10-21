# Landing de Frodosoft — Infraestructura conocida

Desplegada el 21 de octubre de 2026.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS.

## 1. Qué es

La página pública de Frodosoft en `https://www.frodosoft.com.ar/`: quién es, los productos (Kinetic y VetAdmin, con sus mockups), el precio de la suscripción y el contacto por WhatsApp.

Es un **sitio estático**: no tiene base de datos, ni usuarios, ni nada que respaldar fuera del repo.

## 2. Stack y repo

| | |
|---|---|
| Repo | `JP-Rev/FrodoSoft-Branding`, carpeta `landing/` |
| Generador | Astro (`npm run build` → `dist/`) |
| Contenedor | `frodosoft_landing`: nginx:alpine sirviendo `dist/`, publicado en `127.0.0.1:3030` |
| Compose | `landing/docker-compose.yml`, con `name: frodosoft-landing` (convención del VPS, ver `../plan-multiempresa-y-backups.md` sección 0b) |
| Nginx del host | sitio `landing-frodosoft`, copia en [`../nginx/landing-frodosoft.conf`](../nginx/landing-frodosoft.conf) |

En producción no queda Node corriendo: Node solo se usa en el build de la imagen.

## 3. Ubicación

- Código: `/srv/docker/frodosoft-branding` (clon del repo), `landing/` adentro.
- ⚠️ El clon del VPS está hoy en la rama **`claude/gracious-hopper-kz4k57`**, no en `main`. Cuando se mergee, pasarlo a `main` (`git checkout main && git pull`).
- **No hay storage**: nada bajo `/srv/storage/`, nada que agregar al backup.

## 4. Dominio

- Canónico: **`https://www.frodosoft.com.ar`**. El apex (`frodosoft.com.ar`) y todo el `:80` redirigen con `301` a `https://www.…`.
- Cloudflare: el `A` del apex y el `CNAME www → frodosoft.com.ar`, los dos **Proxied**. SSL/TLS **Full (strict)**, con el certificado Origin wildcard de siempre (cubre apex y `www`, no se emitió nada).
- ⚠️ **No borrar el `A` del apex**: es el ancla de todos los CNAME de los subdominios (ver `../vps/seguridad.md` sección 4).

## 5. Desplegar un cambio

```bash
cd /srv/docker/frodosoft-branding && git pull
cd landing && docker compose up -d --build
curl -sI http://127.0.0.1:3030/ | head -1        # HTTP/1.1 200 OK
```

El HTML sale con `Cache-Control: no-cache` y los assets de `/_astro/` llevan hash en el nombre, así que **no hace falta purgar la caché de Cloudflare** después de un deploy.

## 6. Pendiente de diagnosticar

`curl -kI --resolve www.frodosoft.com.ar:443:127.0.0.1 https://www.frodosoft.com.ar/` desde el VPS tiró `curl: (92) HTTP/2 stream 1 was not closed cleanly: PROTOCOL_ERROR` el día del deploy. **No se llegó a averiguar la causa**: el sitio responde bien por Cloudflare (`200` en `www`, `301` en el apex), así que no bloquea nada. El próximo paso sería repetirlo con `--http1.1` y mirar `/var/log/nginx/error.log`. Para probar el origen sin esa duda: `curl -sI http://127.0.0.1:3030/`.
