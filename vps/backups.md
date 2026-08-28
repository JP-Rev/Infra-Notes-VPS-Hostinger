# Backups de las bases de datos del VPS

Esquema de backup para las bases SQLite de las tres apps alojadas (Facturacion-Web, Kinetic, Vet-Admin), teniendo en cuenta que **cada cliente/empresa tiene su propia base separada** y que van apareciendo bases nuevas a medida que se dan de alta clientes.

Script: [`scripts/backup-databases.sh`](scripts/backup-databases.sh).

## 1. Qué se respalda y desde dónde

| App | Ubicación de las bases | Cuántas |
|---|---|---|
| Kinetic | `/srv/storage/kinetic/<slug>/database/kinetic.db` | Una por cliente (hoy: VanesaRodriguez, Prueba) |
| Facturacion-Web | `/srv/storage/frodosoft/<CUIT>_<Nombre>/database/facturacion.db` | Una por empresa (hoy: Vanesa Rodriguez, GreenBox) |
| Vet-Admin | ⚠️ Volumen Docker nombrado `vet-admin_sqlite_data`, **no** en `/srv/storage` | Una (instancia única todavía) |

**Las bases se descubren solas**, no están listadas a mano en el script: busca cualquier `*.db` bajo `/srv/storage/*/*/database/`. Así, cuando se da de alta un cliente nuevo (que es algo que pasa seguido), entra al backup automáticamente sin que nadie se acuerde de editar nada. Verificado: al crear una empresa nueva de prueba, apareció en la corrida siguiente sin tocar el script.

Vet-Admin es la excepción y está listada explícitamente (variable `NAMED_VOLUME_DBS`) porque su base todavía vive en un volumen Docker en vez de un bind mount — ver pendiente en la sección 7.

## 2. Por qué no es un `cp` y por qué eso importa

🔴 **Copiar un archivo `.db` con `cp` mientras la app está corriendo puede dar un backup corrupto o incompleto.** SQLite en modo WAL mantiene parte de los datos en archivos `-wal`/`-shm` aparte; copiar solo el `.db` puede capturar un estado a mitad de una transacción. El backup parece haber funcionado (hay un archivo, tiene tamaño razonable) y recién falla el día que lo necesitás.

El script usa `sqlite3 <db> ".backup <destino>"`, que usa la API de backup online de SQLite: produce un snapshot consistente **sin parar la aplicación** y sin bloquear escrituras. Después de cada snapshot corre `PRAGMA integrity_check` **sobre la copia** (no sobre el original) — lo que importa es que el archivo respaldado sirva, no que el original esté sano.

## 3. Cómo funciona el script

Por cada base encontrada:

1. Snapshot consistente con `.backup` a un archivo temporal.
2. `PRAGMA integrity_check` sobre el snapshot. Si no da `ok`, se descarta y se cuenta como falla.
3. Se comprime a `.db.gz` (las SQLite comprimen muchísimo).

Después:

- Escribe `MANIFEST.sha256` con el hash de cada archivo, para poder verificar más adelante que no se corrompió en tránsito o en el destino externo.
- Los domingos, copia el backup del día a `weekly/<año>-W<semana>/`.
- Rota: conserva **7 diarios + 4 semanales**.
- Sube todo al destino externo con `rclone` (si está configurado).

### Detalle importante: la rotación no corre si hubo fallas

Si alguna base falló, el script **omite la rotación** y sale con código distinto de cero. Así un problema no va borrando silenciosamente los backups buenos de días anteriores mientras genera backups malos — que es la forma clásica en que un esquema de backups termina sin ninguna copia útil.

### Estructura resultante

```
/srv/backups/
├── daily/
│   └── 2026-08-28/
│       ├── frodosoft__27345468272_Vanesa_Rodriguez__facturacion.db.gz
│       ├── frodosoft__20305716619_GreenBox__facturacion.db.gz
│       ├── kinetic__VanesaRodriguez__kinetic.db.gz
│       ├── kinetic__Prueba__kinetic.db.gz
│       ├── vetadmin__vetadmin.db.gz
│       └── MANIFEST.sha256
├── weekly/
│   └── 2026-W35/
└── backup.log
```

El nombre de cada archivo es `<app>__<cliente>__<base>.db.gz`, así se ve de un vistazo a qué cliente pertenece cada copia.

## 4. Instalación en el VPS

```bash
apt-get update && apt-get install -y sqlite3

cd /srv/infra-notes && git pull origin main
cp vps/scripts/backup-databases.sh /srv/scripts/backup-databases.sh
chmod +x /srv/scripts/backup-databases.sh

# Primera corrida manual (solo local, sin subir a ningun lado todavia)
/srv/scripts/backup-databases.sh
ls -la /srv/backups/daily/*/
```

Debería listar una línea `OK` por cada base. Si alguna dice `ERROR`, resolver eso **antes** de programar el cron.

## 5. Copia fuera del VPS (OneDrive, cifrada)

Un backup que solo vive en el mismo VPS no protege contra el escenario que más importa: perder el VPS entero. Se usa `rclone`, que habla con OneDrive, MEGA, S3 y otros.

> **OneDrive vs MEGA:** los dos funcionan, pero el backend de OneDrive en rclone es maduro y estable, mientras que el de MEGA es community-maintained y más frágil para uso automatizado (MEGA aplica límites de tasa y puede bloquear cuentas por acceso programático repetido). Recomendado: OneDrive. Si igual preferís MEGA, el script no cambia — solo el nombre del remote.

### 5.1 Por qué cifrado y no directo

🔴 Estos backups contienen **datos sensibles**: historia clínica de pacientes (Kinetic), fichas veterinarias (Vet-Admin), y datos fiscales + la contraseña de la clave privada de ARCA (Facturacion-Web). Subir eso en claro a un OneDrive personal significa que el contenido queda legible para el proveedor y para cualquiera que acceda a esa cuenta.

`rclone` tiene un backend `crypt` que cifra **contenido y nombres de archivo** en el VPS antes de subir. El proveedor solo ve blobs sin nombre. El costo es una vuelta más de configuración, y vale la pena.

### 5.2 Configuración

```bash
apt-get install -y rclone
rclone config
```

**Paso 1 — el remote de OneDrive.** Nombre `onedrive`, tipo `onedrive`. Cuando pregunte por auto-config, responder **`n`** (el VPS no tiene navegador): rclone imprime un comando `rclone authorize "onedrive"` para correr en tu PC de Windows, que abre el navegador y devuelve un token para pegar de vuelta en el VPS.

**Paso 2 — el remote cifrado encima.** Nombre `backup-cifrado`, tipo `crypt`:

- `remote`: `onedrive:vps-frodosoft-backups`
- `filename_encryption`: `standard`
- `directory_name_encryption`: `true`
- contraseña y salt: dejar que rclone las genere.

🔴 **Guardá la contraseña y el salt del `crypt` FUERA del VPS** (gestor de contraseñas, papel, donde sea). Si se pierde el VPS *y* esas claves, los backups en OneDrive son **irrecuperables** — es cifrado real, no hay forma de recuperarlos. Este es el punto donde más gente se queda sin backup a pesar de tenerlo todo bien configurado.

**Paso 3 — probar antes de automatizar:**

```bash
rclone lsd backup-cifrado:                                   # deberia responder sin error
RCLONE_REMOTE="backup-cifrado:" /srv/scripts/backup-databases.sh
rclone ls backup-cifrado:daily                               # deberia listar los .db.gz
```

## 6. Cron

Una vez que la corrida manual con `RCLONE_REMOTE` funciona:

```bash
crontab -e
```

```cron
# Backup diario de bases a las 03:15 (hora local del VPS, America/Argentina/Buenos_Aires)
15 3 * * * RCLONE_REMOTE="backup-cifrado:" /srv/scripts/backup-databases.sh >> /srv/backups/cron.log 2>&1
```

El script ya escribe su propio log en `/srv/backups/backup.log`; el `cron.log` es red de seguridad por si falla antes de poder loguear.

### Revisar que siga andando

Un backup automático que se rompió y nadie miró es lo mismo que no tener backup. Cada tanto:

```bash
tail -20 /srv/backups/backup.log            # ultima corrida: cuantas fallas?
grep -c ERROR /srv/backups/backup.log       # deberia ser 0
ls -la /srv/backups/daily/                  # el mas reciente es de hoy?
```

## 7. Restaurar una base

**El procedimiento de restore hay que probarlo al menos una vez** con una base de prueba, no el día que hace falta de verdad.

### Kinetic o Facturacion-Web (bind mount)

```bash
# 1. Parar la app de ESE cliente (las demas siguen andando)
cd /srv/docker/kinetic/clientes/VanesaRodriguez     # o facturacion-web/clientes/<slug>
docker compose down

# 2. Guardar la base actual por las dudas (no sobrescribir a ciegas)
mv /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db \
   /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db.antes-de-restaurar

# 3. Restaurar
gunzip -c /srv/backups/daily/2026-08-28/kinetic__VanesaRodriguez__kinetic.db.gz \
  > /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db

# 4. Verificar ANTES de levantar
sqlite3 /srv/storage/kinetic/VanesaRodriguez/database/kinetic.db "PRAGMA integrity_check;"
# tiene que decir: ok

# 5. Levantar
docker compose up -d
docker compose logs --tail=50 server
```

### Vet-Admin (volumen Docker)

Mismo procedimiento, pero la base no está en `/srv/storage`. Primero hay que ubicar el volumen:

```bash
docker volume inspect -f '{{.Mountpoint}}' vet-admin_sqlite_data
# ej: /var/lib/docker/volumes/vet-admin_sqlite_data/_data
```

y restaurar `vetadmin.db` ahí dentro, con el stack parado.

### Bajar un backup desde OneDrive

```bash
rclone copy backup-cifrado:daily/2026-08-28 /tmp/restore/
ls /tmp/restore/
```

## 8. Qué NO cubre este esquema todavía

Este script respalda **las bases de datos**, que es lo más crítico y lo que cambia todos los días. Queda pendiente, aparte:

- **Los documentos y archivos subidos**: `/srv/storage/kinetic/<slug>/uploads/`, `/srv/storage/frodosoft/<empresa>/{certificados,comprobantes}/`. Son de otro perfil (grandes, casi nunca cambian, solo se agregan), así que empaquetarlos todos los días sería un desperdicio — conviene un `rclone sync` aparte, con menos frecuencia, que solo sube lo nuevo. **Los certificados ARCA de cada empresa están acá y no son reemplazables trivialmente** (hay que volver a generarlos y autorizarlos en AFIP), así que esto no debería quedar pendiente mucho tiempo.
- **Restaurar el VPS entero** (Nginx, compose, `.env` de cada cliente). Los `.env` contienen `JWT_SECRET` y no están en ningún repo — si se pierde el VPS, hoy habría que regenerarlos (invalidando las sesiones activas, que es molesto pero no fatal).
- **Prueba de restore real**: nadie restauró todavía una base desde un backup de producción. Hasta que eso pase, el esquema está verificado en pruebas pero no en la realidad.

## 9. Pendientes

- [ ] Instalar `sqlite3` y el script en el VPS, correr la primera vez a mano.
- [ ] Configurar `rclone` con OneDrive + `crypt`, guardar la contraseña del crypt fuera del VPS.
- [ ] Programar el cron diario.
- [ ] Hacer una prueba de restore real (idealmente sobre el cliente `Prueba` de Kinetic, que no tiene datos reales).
- [ ] Backup de documentos/uploads (`rclone sync` aparte) — ver sección 8.
- [ ] Migrar la base de Vet-Admin de volumen Docker a bind mount bajo `/srv/storage/vetadmin/`, para que quede igual que las otras dos y entre en el descubrimiento automático. Hoy funciona porque está listada explícitamente, pero es una excepción innecesaria.

## 10. Estado de verificación

El script se probó de punta a punta contra un árbol de prueba que imita la estructura real del VPS (no se corrió contra el VPS real desde la sesión que lo escribió). Casos verificados:

- Las 5 bases (2 de Kinetic, 2 de Facturacion-Web, 1 de Vet-Admin en volumen Docker) se respaldan correctamente.
- **Un backup restaurado conserva todos los datos** e `integrity_check` da `ok`.
- Una base corrupta se detecta, se reporta como `ERROR`, y **bloquea la rotación** (no borra backups buenos).
- Una base faltante se reporta sin cortar el backup de las demás.
- La rotación deja exactamente 7 diarios, conservando los más recientes.
- La promoción semanal copia el backup del día a `weekly/`.
- Una empresa nueva aparece en el backup sin editar el script.

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) — plan general (sección 6 apunta acá).
- [`../proyectos/kinetic.md`](../proyectos/kinetic.md) / [`../proyectos/facturacion-web.md`](../proyectos/facturacion-web.md) / [`../proyectos/vet-admin.md`](../proyectos/vet-admin.md).
