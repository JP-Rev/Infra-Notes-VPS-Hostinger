# Monitoreos — Infraestructura conocida

Relevado el 11 de septiembre de 2026, a partir del sitio de Nginx y de `docker ps` del VPS. Se incorporó al inventario un tiempo después de haberse desplegado, así que **hay huecos marcados como "a confirmar"** — completarlos cuando haya acceso al repo de la app.

> Ver también [`../vps/servidor-base.md`](../vps/servidor-base.md) para datos generales del VPS.

## 1. Qué es

App de cliente (mismo nivel que Kinetic o Vet-Admin, **no** es una herramienta de administración del VPS). Maneja fichas con **carga de fotos** — hasta 8 imágenes de 12 MB en un solo envío.

⚠️ **A confirmar:** qué monitorea exactamente y de qué cliente es. El nombre del contenedor (`monitoreos-rivara`) sugiere que el cliente es "Rivara".

## 2. Ubicación

| Elemento | Valor |
|---|---|
| Ruta del proyecto en el VPS | `/srv/docker/monitoreos-rivara` |
| Storage persistente | `/srv/storage/monitoreos-rivara/` |
| Repositorio Git | ⚠️ **A confirmar** — no está en la organización relevada |
| Acceso público | `https://monitoreos.frodosoft.com.ar/` |

## 3. Contenedor

| Contenedor | Imagen | Puerto host |
|---|---|---|
| `monitoreos-rivara` | `monitoreos-rivara:local` | `127.0.0.1:3021` → `80` |

**Un solo contenedor**, a diferencia del resto de las apps del VPS: el mismo Express sirve el frontend **y** las rutas `/api`. Por eso el sitio de Nginx no necesita rutear `/api/` por separado — va todo al mismo `proxy_pass`.

⚠️ La imagen es `:local`, o sea **construida en el propio VPS**, no traída de un registry. Eso significa que para reconstruirla hace falta el código fuente presente en el servidor: si se pierde el VPS y el repo no está en otro lado, la imagen no se puede regenerar. Es el hueco más importante de este proyecto.

## 4. Storage

```
/srv/storage/monitoreos-rivara/
├── database/                       ← SQLite de la app
├── fotos/<AAAA-MM>/*.png           ← fotos subidas, agrupadas por mes
└── backup-antes-de-emails.db       ← backup manual suelto (ver seccion 6)
```

Cumple la convención del VPS (todo bajo `/srv/storage/`), así que **entra en los backups automáticos**. Ver sección 6.

## 5. Nginx

Archivo: `/etc/nginx/sites-available/monitoreos-frodosoft`. Copia versionada: [`../nginx/monitoreos-frodosoft.conf`](../nginx/monitoreos-frodosoft.conf).

El original vive en el repo de la app (`/srv/docker/monitoreos-rivara/nginx/`); la copia de este repo está para tener el inventario completo del VPS en un solo lugar.

Detalle propio: `client_max_body_size 100M` en vez de los 50M del resto, por la carga de fotos. Con 50M, subir 5 fotos de teléfono se caía con `413` y en la app se veía como "no se pudo guardar", sin indicar que el que cortaba era el proxy.

⚠️ **Cloudflare corta en 100 MB** en el plan gratuito, así que ese es el techo real aunque Nginx permita más.

## 6. Backups

| Qué | ¿Respaldado? |
|---|---|
| `database/*.db` | ✅ Snapshot consistente con `sqlite3 .backup` |
| `fotos/**` | ✅ Sync incremental a OneDrive cifrado |
| `backup-antes-de-emails.db` | ✅ **Desde el 11/09** — antes no, ver abajo |

### 🔴 Agujero encontrado y corregido (11/09)

`backup-antes-de-emails.db` está en la **raíz** de la carpeta del proyecto, no dentro de `database/`. Eso lo dejaba fuera de **los dos** scripts de backup:

- `backup-databases.sh` solo buscaba `.db` dentro de una carpeta `database/`.
- `backup-storage.sh` excluye todos los `*.db` a propósito, para no copiar bases en crudo mientras la app escribe.

Resultado: un `.db` suelto en cualquier otro lado **no lo respaldaba nadie**, y nada avisaba de eso.

Corregido en `backup-databases.sh`: ahora busca **todas** las bases bajo `/srv/storage`, sin exigir la carpeta `database/`. Verificado que las etiquetas de las bases existentes no cambiaron y que el archivo suelto restaura con `integrity_check: ok`.

⚠️ **Convención igual:** las bases nuevas van en `<proyecto>/database/`. El fix es una red de seguridad, no una licencia para dejar bases sueltas.

## 7. Diferencias con el resto de las apps del VPS

| | Kinetic / Vet-Admin / Facturacion-Web | Monitoreos |
|---|---|---|
| Contenedores | `client` + `server` separados | **uno solo** (Express sirve todo) |
| Multiempresa | Kinetic y Facturacion-Web: sí, por cliente | No, instancia única |
| Imagen | Construida desde el repo | `:local`, construida en el VPS |
| Subida de archivos | 50M | 100M (fotos) |

## 8. Pendientes

- [ ] **Confirmar dónde está el repositorio Git de la app.** Es lo más urgente: la imagen es `:local`, así que sin el código no se puede reconstruir el contenedor si se pierde el VPS.
- [ ] Confirmar qué monitorea y de qué cliente es, para completar la sección 1.
- [ ] Revisar si `backup-antes-de-emails.db` sigue haciendo falta. Si fue un respaldo puntual de una migración ya terminada, conviene borrarlo o moverlo fuera de `/srv/storage/` — ocupa lugar en cada backup diario sin aportar.
- [ ] Si alguna vez pasa a multiempresa: `name:` explícito en cada `docker-compose.yml` por cliente, ver [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) sección 0b.
