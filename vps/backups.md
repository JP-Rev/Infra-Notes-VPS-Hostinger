# Backups del VPS

Esquema de backup del VPS, en tres piezas que se respaldan distinto porque tienen perfiles distintos:

| Qué | Script | Cómo | Frecuencia |
|---|---|---|---|
| **Bases SQLite** (una por cliente/empresa) | [`scripts/backup-databases.sh`](scripts/backup-databases.sh) | Snapshot consistente + compresión, 7 diarios + 4 semanales | Diaria |
| **Archivos de `/srv/storage`** (estudios, formularios, certificados ARCA, planillas) | [`scripts/backup-storage.sh`](scripts/backup-storage.sh) | `rclone sync` incremental con archivo de borrados | Diaria |
| **Configuración del VPS** (`.env` con secretos, Nginx, cron, UFW) | [`scripts/backup-config.sh`](scripts/backup-config.sh) | Tarball, 14 copias | Diaria |

Dos corridas por día: **3:15** (la principal, con mail) y **19:30** al cierre de la jornada (solo avisa si falla). La segunda **pisa** a la primera: da una copia más fresca, no un segundo punto de restauración — ver sección 8.

Las tres dejan **copia local en `/srv/backups`** y **copia cifrada fuera del VPS**.

### Cuánto pasado se conserva

| Qué | Se conservan | Alcance real | Variable |
|---|---|---|---|
| Bases — diarias | **7** | Cualquier día de la última semana | `KEEP_DAILY` |
| Bases — semanales | **4** | Los últimos 4 domingos (~1 mes) | `KEEP_WEEKLY` |
| Configuración del VPS | **14** paquetes | Últimos 14 días | `KEEP_CONFIG` |
| Storage — archivo de borrados | **30 días** | Lo borrado o pisado en el último mes | `KEEP_ARCHIVE_DAYS` |

Aplica igual a la copia local y a la de OneDrive.

⚠️ **El storage funciona distinto y conviene tenerlo claro:** `actual/` es un espejo del estado de hoy, **sin versiones**. Los 30 días aplican solo a lo que se **borró o se pisó** (que va a `archivo/<fecha>/`). O sea: un archivo que sigue existiendo está siempre en su versión actual; uno borrado hace 10 días se recupera, uno borrado hace 40 ya no.

Para cambiar la retención no hace falta tocar los scripts — son variables de entorno en la línea del cron:

```cron
15 3 * * * KEEP_DAILY=14 KEEP_WEEKLY=8 /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
```

Las bases comprimen muchísimo (la más grande, Kinetic/VanesaRodriguez, ocupa 316 KB), así que duplicar su retención es casi gratis en disco. El que pesa es el storage: ~709 MB.

[`scripts/backup-all.sh`](scripts/backup-all.sh) las corre a las tres y manda **un mail HTML con el resumen** — es lo que está en el cron (sección 8). [`scripts/backup-listar.sh`](scripts/backup-listar.sh) muestra qué hay en OneDrive con nombres legibles (sección 9).

> **Para restaurar la máquina entera** (sistema operativo incluido) no sirve ninguno de estos scripts: se usan los **snapshots de Hostinger**, a nivel hipervisor. Ver sección 7.

## 1. Bases de datos: qué se respalda y desde dónde

| App | Ubicación de las bases | Cuántas |
|---|---|---|
| Kinetic | `/srv/storage/kinetic/<slug>/database/kinetic.db` | Una por cliente (hoy: VanesaRodriguez, Prueba) |
| Facturacion-Web | `/srv/storage/frodosoft/<CUIT>_<Nombre>/database/facturacion.db` | Una por empresa (hoy: Vanesa Rodriguez, GreenBox) |
| Vet-Admin | ⚠️ Volumen Docker nombrado `vet-admin_sqlite_data`, **no** en `/srv/storage` | Una (instancia única todavía) |

**Las bases se descubren solas**, no están listadas a mano en el script: busca **cualquier `*.db` bajo `/srv/storage`**, a cualquier profundidad. Así, cuando se da de alta un cliente nuevo (que es algo que pasa seguido), entra al backup automáticamente sin que nadie se acuerde de editar nada. Verificado: al crear una empresa nueva de prueba, apareció en la corrida siguiente sin tocar el script.

### 🔴 Agujero corregido el 11/09: bases fuera de una carpeta `database/`

El script **exigía antes** que la base estuviera dentro de una carpeta `database/` (`-path '*/database/*'`). Eso dejaba un hueco entre los dos scripts:

- `backup-databases.sh` ignoraba cualquier `.db` que no estuviera en `database/`.
- `backup-storage.sh` excluye **todos** los `*.db` a propósito, para no copiar bases en crudo mientras la app escribe.

Resultado: **una base suelta en cualquier otro lado no la respaldaba nadie, y nada avisaba.**

Lo destapó un caso real: la app Monitoreos guardaba un `backup-antes-de-emails.db` en la raíz de su carpeta de storage, invisible para los dos scripts durante semanas.

Ahora se buscan todas las bases bajo `/srv/storage` sin importar la profundidad. La etiqueta sale de la ruta relativa sacando el componente `database`, así que **las etiquetas de las bases existentes no cambiaron**:

| Ruta | Etiqueta |
|---|---|
| `kinetic/VanesaRodriguez/database/kinetic.db` | `kinetic__VanesaRodriguez__kinetic` (igual que antes) |
| `monitoreos-rivara/database/monitoreos.db` | `monitoreos-rivara__monitoreos` |
| `monitoreos-rivara/backup-antes-de-emails.db` | `monitoreos-rivara__backup-antes-de-emails` |

⚠️ **La convención no cambia:** las bases van en `<proyecto>/database/`. El fix es una red de seguridad, no una licencia para dejar bases sueltas por ahí.

Vet-Admin es la excepción y está listada explícitamente (variable `NAMED_VOLUME_DBS`) porque su base todavía vive en un volumen Docker en vez de un bind mount — ver pendiente en la sección 9.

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

## 4. Archivos de `/srv/storage`

Script: [`scripts/backup-storage.sh`](scripts/backup-storage.sh).

Acá viven los datos que no están en ninguna base: estudios y formularios ART de Kinetic (`uploads/drive-sync/`), certificados ARCA y comprobantes de Facturacion-Web, planillas sueltas.

### Se sincroniza el árbol entero, no una lista de subcarpetas

En `/srv/storage/kinetic/VanesaRodriguez/` hay un `Consultorio.xlsx` **en la raíz del slug**, fuera de `database/` y de `uploads/`. Un backup que enumerara subcarpetas conocidas lo dejaría afuera sin avisar. Por eso se sincroniza todo `/srv/storage` excluyendo únicamente las bases (que ya respalda el otro script con un snapshot consistente — copiar el `.db` en crudo mientras la app escribe es justo lo que hay que evitar).

### Por qué `rclone sync` y no un tar diario

Estos archivos son muchos, grandes y casi nunca cambian: solo se agregan. Volver a empaquetar todo cada noche gastaría disco y ancho de banda subiendo una y otra vez lo mismo. `rclone` transfiere solo lo que cambió.

### El archivo de borrados (`--backup-dir`)

🔴 `rclone sync` a secas hace un **espejo**: si un archivo se borra en el VPS — por error, por un bug, o por alguien malintencionado — el sync propaga ese borrado al destino y la única copia desaparece. Con `--backup-dir`, lo que se iba a borrar o pisar se mueve antes a `archivo/<fecha>/`. **Esa es la diferencia entre un espejo y un backup.**

Se conservan 30 días de borrados (`KEEP_ARCHIVE_DAYS`). Verificado: al borrar una carpeta y pisar un archivo, ambos quedaron recuperables en `archivo/` con su contenido original.

### Estructura resultante

```
/srv/backups/storage/          ← copia local
├── actual/                    ← espejo del estado de hoy
│   ├── kinetic/VanesaRodriguez/Consultorio.xlsx
│   ├── kinetic/VanesaRodriguez/uploads/drive-sync/...
│   └── frodosoft/<empresa>/{certificados,comprobantes}/...
└── archivo/2026-08-28/        ← lo borrado o pisado ese dia
```

La copia externa tiene la misma estructura. **Las dos se sincronizan desde el origen, no una de la otra**: si el externo dependiera de la copia local, un disco con problemas en el VPS se propagaría al backup de afuera — que es exactamente contra lo que el backup de afuera tiene que proteger.

## 5. Configuración del VPS

Script: [`scripts/backup-config.sh`](scripts/backup-config.sh).

Lo que no vive en ningún repo y habría que reconstruir a mano si se pierde el servidor:

- **`.env` de cada cliente/empresa** — contienen `JWT_SECRET`. Es el hueco más grave: si se pierden, hay que regenerarlos e invalidar todas las sesiones activas.
- **Secretos de Docker** — `/srv/docker/mail/secrets/mailgun_smtp_password.txt`.
- **Nginx** — `sites-available/`, `nginx.conf`, qué sitios están habilitados, `.htpasswd_admin_tools`.
- **`docker-compose.yml` de cada cliente** — están en los repos, pero acá queda el estado exacto que estaba corriendo, sin depender de que el repo no haya cambiado desde el último deploy.
- **Estado del sistema** — crontab, `cron.d`, reglas de UFW, lista de contenedores/volúmenes/redes, paquetes instalados, `sshd_config`, `authorized_keys`.

Sale un `config-<fecha>.tar.gz` en `/srv/backups/config/`, se conservan 14.

🔴 **Ese tarball tiene secretos en claro.** Se crea con permisos `600` y **solo puede subirse al remote cifrado** (sección 6). Las claves privadas SSH no se respaldan a propósito.

## 6. Instalación en el VPS

```bash
apt-get update && apt-get install -y sqlite3 rclone

cd /srv/infra-notes && git pull origin main
cp vps/scripts/backup-*.sh /srv/scripts/
chmod +x /srv/scripts/backup-*.sh

# Crear la carpeta de storage de Vet-Admin (todavia no existe)
mkdir -p /srv/storage/vetadmin

# Primera corrida manual (solo local, sin subir a ningun lado todavia)
/srv/scripts/backup-databases.sh
/srv/scripts/backup-storage.sh
/srv/scripts/backup-config.sh

ls -la /srv/backups/daily/*/ /srv/backups/storage/actual/ /srv/backups/config/
```

`backup-databases.sh` debería listar una línea `OK` por cada base. Si alguna dice `ERROR`, resolver eso **antes** de programar el cron.

⚠️ **Antes de activar la copia local de storage, mirar el espacio libre** (`df -h /`): duplica en disco todo lo que haya en `/srv/storage`. Si queda justo, se desactiva con `LOCAL_DEST=""` y queda solo la copia externa.

## 7. Copia fuera del VPS (OneDrive, cifrada)

Un backup que solo vive en el mismo VPS no protege contra el escenario que más importa: perder el VPS entero. Se usa `rclone`, que habla con OneDrive, MEGA, S3 y otros.

> **OneDrive vs MEGA:** los dos funcionan, pero el backend de OneDrive en rclone es maduro y estable, mientras que el de MEGA es community-maintained y más frágil para uso automatizado (MEGA aplica límites de tasa y puede bloquear cuentas por acceso programático repetido). Recomendado: OneDrive. Si igual preferís MEGA, el script no cambia — solo el nombre del remote.

### 7.1 Por qué cifrado y no directo

🔴 Estos backups contienen **datos sensibles**: historia clínica de pacientes (Kinetic), fichas veterinarias (Vet-Admin), y datos fiscales + la contraseña de la clave privada de ARCA (Facturacion-Web). Subir eso en claro a un OneDrive personal significa que el contenido queda legible para el proveedor y para cualquiera que acceda a esa cuenta.

`rclone` tiene un backend `crypt` que cifra **contenido y nombres de archivo** en el VPS antes de subir. El proveedor solo ve blobs sin nombre. El costo es una vuelta más de configuración, y vale la pena.

### 7.2 Configuración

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

RCLONE_REMOTE="backup-cifrado:bases"   /srv/scripts/backup-databases.sh
STORAGE_DEST="backup-cifrado:storage"  /srv/scripts/backup-storage.sh
CONFIG_DEST="backup-cifrado:config"    /srv/scripts/backup-config.sh

rclone ls backup-cifrado:bases/daily                         # deberia listar los .db.gz
rclone ls backup-cifrado:storage/actual | head
```

## 8. Cron y aviso por mail

Script: [`scripts/backup-all.sh`](scripts/backup-all.sh).

Corre los tres backups y manda **un solo mail** con el resumen a `juanpabloreale24@gmail.com`. Es lo que va en el cron — una línea en vez de tres:

```bash
crontab -e
```

```cron
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Backups del VPS + aviso por mail (hora local, America/Argentina/Buenos_Aires)
15 3  * * * /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
30 19 * * * MAIL_WHEN=fallas /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
```

### Por qué dos corridas, y qué da cada una

La de las 3:15 es la principal y **manda el mail siempre**: es el latido diario que confirma que el sistema está vivo. La de las 19:30 corre con `MAIL_WHEN=fallas`, así que **solo avisa si algo sale mal** — si no, no duplica el correo.

Lo que gana la segunda corrida: **queda respaldada la jornada laboral completa**. Con una sola corrida a las 3:15, una caída a media tarde se llevaba todo lo trabajado ese día. Corriendo al cierre (19:30), lo único expuesto es lo que se haga de noche.

Se eligió el cierre del día y no el mediodía a propósito: el mediodía acorta la ventana máxima (de ~24 h a ~12 h) pero deja sin respaldar toda la tarde hasta la madrugada siguiente. Al cierre se captura el día entero, que es lo que realmente duele perder.

⚠️ **Lo que NO da: un segundo punto de restauración del mismo día.** Todo se indexa por fecha (`daily/<fecha>`, `config-<fecha>.tar.gz`), así que la corrida de la tarde **pisa** la de la mañana. Verificado corriendo los scripts dos veces el mismo día: queda **un** directorio diario, con el contenido más reciente.

La consecuencia práctica a tener presente: si alguien borra datos a las 10:00, la corrida de las 19:30 captura el estado ya sin esos datos y sobrescribe la copia buena de la mañana. En ese caso hay que ir a la de **ayer** — que sigue estando, porque se conservan 7 días. Es un costo acotado.

💡 Si en algún momento interesa más *acortar la ventana máxima* que *capturar la jornada*, la alternativa es moverla al mediodía (`15 14 * * *`). Y si hiciera falta cubrir las dos cosas, se pueden tener las tres corridas: nada en los scripts lo impide, el costo es disco y un poco de subida.

La línea `PATH` no es decorativa: cron corre con un PATH mínimo y sin ella `rclone`/`sqlite3`/`docker` pueden no encontrarse, con el backup fallando solo de noche y andando bien a mano.

Cada script sigue escribiendo su propio log en `/srv/backups/` (`backup.log`, `backup-storage.log`, `backup-config.log`, `backup-mail.log`); el `cron.log` es red de seguridad por si algo falla antes de poder loguear.

### Cómo manda el mail

Sale por el **relay compartido del VPS** (ver [`mail.md`](mail.md)), con remitente `noreply@mail.frodosoft.com.ar`.

⚠️ **Detalle que importa**: los scripts de backup corren en el **host**, no en un contenedor. Por eso le hablan al relay por `127.0.0.1:2525` (el puerto publicado) y **no** por la red `mail_net` — esa es para los contenedores de las apps. Es el caso de uso para el que existe ese puerto publicado.

Se usa `curl`, que soporta SMTP y ya viene instalado: no hace falta `swaks`, `mailx` ni `msmtp`, ni configurar nada aparte.

### El asunto dice todo

```
[VPS Backup] OK -- 2026-08-31
[VPS Backup] FALLO - bases -- 2026-08-31
```

El cuerpo es HTML (con parte alternativa en texto plano para clientes que no lo muestren): banner verde/rojo según el resultado, tabla de los tres pasos con duración, **tabla de bases con app, cliente/empresa y tamaño** — los slugs se muestran legibles (`27345468272_Vanesa_Rodriguez` → "Vanesa Rodriguez" + CUIT aparte) — más espacio en disco y estado de las copias.

**El log completo solo aparece cuando algo falla.** En una corrida OK no aporta y convierte el mail en algo que nadie lee.

Una base que falla aparece igual en la tabla, marcada en rojo. Si solo se listaran las exitosas, faltaría una fila y se leerían cinco OK en verde sin notar la ausencia.

### Opciones

| Variable | Default | Para qué |
|---|---|---|
| `MAIL_TO` | `juanpabloreale24@gmail.com` | Destinatario |
| `MAIL_WHEN` | `siempre` | `fallas` para que solo avise cuando algo sale mal |
| `MAIL_DEBUG` | `0` | `1` deja el diálogo SMTP completo y el mensaje armado en `/srv/backups/`, para diagnosticar |

Sobre `MAIL_WHEN`: hoy manda mail todos los días. Si con el tiempo el mail diario se vuelve ruido que dejás de leer —que es el modo clásico en que un aviso deja de servir— conviene pasarlo a `fallas`:

```cron
15 3 * * * MAIL_WHEN=fallas /srv/scripts/backup-all.sh >> /srv/backups/cron.log 2>&1
```

El riesgo del modo `fallas` es el inverso: si el cron se rompe entero, la ausencia de mail no se nota. Un intermedio razonable es dejarlo en `siempre` y filtrar en Gmail los que digan `OK`, así el `FALLO` salta a la vista pero el diario sigue confirmando que el sistema está vivo.

### Si el aviso falla, el backup no se pierde

Un error al mandar el mail se registra en `/srv/backups/backup-mail.log` pero **no** afecta el resultado del backup, que ya está hecho. El código de salida de `backup-all.sh` refleja los backups, no el mail.

### Revisar que siga andando

Un backup automático que se rompió y nadie miró es lo mismo que no tener backup. Cada tanto:

```bash
tail -20 /srv/backups/backup.log            # bases: ultima corrida, cuantas fallas?
tail -20 /srv/backups/backup-storage.log    # archivos
tail -20 /srv/backups/backup-config.log     # configuracion
grep -c ERROR /srv/backups/backup*.log      # deberia ser 0 en todos
ls -la /srv/backups/daily/                  # el mas reciente es de hoy?
```

## 9. Restaurar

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

### Archivos de storage

```bash
# Un archivo borrado por error hoy: esta en el archivo del dia
ls /srv/backups/storage/archivo/2026-08-28/kinetic/VanesaRodriguez/uploads/
cp /srv/backups/storage/archivo/2026-08-28/kinetic/VanesaRodriguez/uploads/estudio.pdf \
   /srv/storage/kinetic/VanesaRodriguez/uploads/

# Restaurar toda la carpeta de un cliente al estado del ultimo sync
rclone copy /srv/backups/storage/actual/kinetic/VanesaRodriguez \
            /srv/storage/kinetic/VanesaRodriguez
```

### Configuración

```bash
mkdir -p /tmp/restore-config
tar -xzf /srv/backups/config/config-2026-08-28.tar.gz -C /tmp/restore-config
ls /tmp/restore-config/config/          # docker/ nginx/ sistema/
```

Los `.env` se copian de vuelta a `/srv/docker/<app>/clientes/<slug>/.env`, los sitios de Nginx a `/etc/nginx/sites-available/` (y recrear los symlinks de `sites-enabled/` según `sites-enabled.txt`), y `nginx -t && systemctl reload nginx`.

### Bajar un backup desde OneDrive

```bash
rclone copy backup-cifrado:bases/daily/2026-08-28 /tmp/restore/
rclone copy backup-cifrado:config /tmp/restore-config/
ls /tmp/restore/
```

### Ver qué hay en OneDrive (los nombres se ven cifrados)

En la web de OneDrive los archivos aparecen como `a434h772uqh2l45oe4cpbpghj8/08vlg34l.../vt0rq3lm...`. **Eso es correcto y esperado**: es lo único que ve Microsoft, y es el punto del cifrado — ahí adentro hay historias clínicas y datos fiscales.

Nunca hace falta mirar OneDrive directamente. A través del remote `backup-cifrado`, rclone descifra los nombres al vuelo:

```bash
/srv/scripts/backup-listar.sh              # resumen de todo, legible
/srv/scripts/backup-listar.sh bases        # copias diarias y su contenido
/srv/scripts/backup-listar.sh storage      # archivos por app y cliente
/srv/scripts/backup-listar.sh config       # paquetes de configuracion
/srv/scripts/backup-listar.sh storage kinetic/VanesaRodriguez   # una subruta
```

O directamente con rclone:

```bash
rclone ls backup-cifrado:bases/daily        # nombres legibles
rclone tree backup-cifrado:storage/actual
```

> **¿Y si quisiera ver nombres legibles en la web de OneDrive?** Habría que poner `filename_encryption: off` en el remote crypt: el contenido seguiría cifrado, pero los nombres no. No conviene — las rutas por sí solas revelan a Microsoft los nombres de los clientes, los CUITs de las empresas y la estructura de los datos de pacientes. La contrapartida de tener que usar rclone para explorar es barata.

## 9b. Verificar que el backup sirve (sin restaurar)

`backup-databases.sh` ya corre `integrity_check` sobre cada copia, pero eso solo dice que **el archivo no está corrupto** — no que su contenido sea el que corresponde. Un backup puede estar perfectamente sano y aun así ser inútil: de un cliente que se dejó de respaldar, de una base vacía, o de hace tres semanas.

[`scripts/backup-verificar.sh`](scripts/backup-verificar.sh) cubre ese hueco. **Solo lee**: no toca producción ni los backups.

```bash
/srv/scripts/backup-verificar.sh                  # todos los clientes de Kinetic
/srv/scripts/backup-verificar.sh VanesaRodriguez  # uno solo
APP=frodosoft /srv/scripts/backup-verificar.sh    # Facturacion-Web
```

Para cada cliente: descomprime la copia más reciente a un temporal, le corre `integrity_check`, valida el hash contra `MANIFEST.sha256`, **compara la cantidad de filas de cada tabla contra la base viva**, y compara los archivos de `uploads/` contra `/srv/backups/storage`. Sale con código 1 si encuentra algo mal, así que sirve para cron.

### Cómo leer la comparación de filas

La salida es una tabla por cliente:

```
  TABLA                      BACKUP    EN VIVO   ESTADO
  ----------------------------------------------------------------
  Patient                       426        429   +3 desde el backup
  Session                        50         50   =
```

**Que el backup tenga menos filas que la base viva es lo normal y esperado**, no un problema: el backup es una foto de la madrugada y la app siguió trabajando. Lo que importa es que la diferencia sea coherente con el tiempo transcurrido.

Lo que sí hay que mirar:

| Señal | Qué significa |
|---|---|
| `FALLA no hay backup para este cliente` | Ese consultorio **no se está respaldando**. Lo más grave que puede reportar. |
| `el backup tiene N MAS` | Se borraron filas en producción, o se está comparando contra el cliente equivocado. Investigar. |
| `integrity_check` / `.gz corrupto` | La copia no sirve. El backup de hoy hay que rehacerlo. |
| El hash no coincide con el manifiesto | El archivo se alteró o quedó incompleto después de generarse. |
| Faltan archivos de `uploads/` | La base estaría a salvo pero **los documentos de pacientes no**. |
| Backup de más de 48h | El cron dejó de correr. |

Las tablas se leen del propio backup en vez de estar escritas a mano en el script, así un cambio de schema no lo deja verificando tablas que ya no existen sin avisar.

⚠️ **Esto no reemplaza probar un restore.** Verifica que el backup está, es coherente y no está corrupto — que es lo que se puede chequear a diario sin tocar nada. La prueba definitiva sigue siendo restaurar en una copia y levantar la app: ver sección 9.

## 10. La máquina entera: snapshots de Hostinger

Los tres scripts cubren **los datos y la configuración**, que es lo que no se puede reconstruir. No cubren el sistema operativo, y a propósito.

**Sacar una imagen del disco desde adentro del propio VPS no sirve bien**: son ~96 GB, el filesystem cambia mientras se copia (la imagen queda inconsistente), y no incluye particionado ni bootloader. Para eso está el **snapshot de Hostinger**, que corre a nivel del hipervisor: captura la máquina entera de forma consistente y la restaura con un click.

Es una opción del panel de Hostinger, no un script. Conviene:

1. Activar los backups/snapshots automáticos que ofrezca el plan.
2. Sacar un snapshot manual **antes** de cada cambio grande (migrar una base, actualizar Nginx, cambiar el modelo de deploy de una app).

Los dos esquemas son complementarios y ninguno reemplaza al otro:

| | Snapshot de Hostinger | Estos scripts |
|---|---|---|
| Restaura | La máquina entera | Un cliente, un archivo, una config |
| Granularidad | Todo o nada | Por base / por archivo / por día |
| Vive en | Infraestructura de Hostinger | Copia local **+** OneDrive cifrado |
| Sirve si | Se rompe el VPS | Se borró un dato, o se perdió la cuenta de Hostinger |

El punto de la última fila importa: si el problema es la cuenta de Hostinger (impago, suspensión, cierre), los snapshots se van con ella. La copia en OneDrive es la que sobrevive a eso.

## 11. Qué NO cubre este esquema todavía

- **Prueba de restore real**: nadie restauró todavía una base desde un backup de producción. Hasta que eso pase, el esquema está verificado en pruebas pero no en la realidad. Es el pendiente más importante de la lista.
- **Las claves privadas SSH** no se respaldan a propósito (`backup-config.sh` guarda solo `authorized_keys`). Si se pierde el VPS, se generan nuevas.
- **El aviso por mail depende del propio VPS**: si el servidor está caído o el relay roto, no llega ni el mail de error. Detecta backups fallidos, no un VPS muerto. Para eso sirve notar la ausencia del mail diario (ver `MAIL_WHEN` en la sección 8) o un monitoreo externo.

## 12. Estado del despliegue

**Desplegado y funcionando en el VPS el 28/08/2026.**

- [x] `sqlite3`, `rclone` y los tres scripts instalados en `/srv/scripts/`.
- [x] `/srv/storage/vetadmin/` creada (vacía todavía — no aparece en el backup hasta que tenga archivos, rclone no sincroniza directorios vacíos).
- [x] Espacio verificado: `/srv/storage` 709 MB, disco al 12% (85 GB libres). La copia local no es problema de espacio.
- [x] Primera corrida local de los tres scripts: OK. **613 archivos en origen = 613 en el backup.**
- [x] `rclone` configurado: remote `onedrive-vps-backups` (OneDrive personal, 30 GiB, 27,3 libres) + remote `backup-cifrado` (crypt) encima.
- [x] **Cifrado verificado de punta a punta**: el mismo archivo se ve como `kinetic/VanesaRodriguez/Consultorio.xlsx` (184.882 B) a través del crypt y como `a434h772uqh2l45oe4cpbpghj8/08vlg34l.../vt0rq3lm...` (184.962 B) mirando el OneDrive directo. Nombres de archivo y de carpeta opacos.
- [x] Primera subida completa: bases y config instantáneas; storage 709 MB en ~5 min (10:42→10:47). Las siguientes son incrementales.
- [x] Cron diario programado, con `PATH` explícito porque cron corre con un PATH mínimo.
- [x] Aviso por mail a `juanpabloreale24@gmail.com` vía el relay compartido, con `backup-all.sh` (sección 8).

### Pendientes

- [ ] **Prueba de restore real** — el pendiente más importante. Idealmente sobre el cliente `Prueba` de Kinetic, que no tiene datos reales.
- [ ] Activar los snapshots de Hostinger (sección 10) para poder recuperar la máquina entera.
- [ ] Confirmar a los pocos días que el cron corre solo: que llegue el mail diario y que el `daily/` más reciente sea de hoy.
- [ ] Migrar la base de Vet-Admin de volumen Docker a bind mount bajo `/srv/storage/vetadmin/database/`, para que quede igual que las otras dos y entre en el descubrimiento automático. Hoy funciona porque está listada explícitamente, pero es una excepción innecesaria.
- [ ] Aviso por mail cuando un backup falla (ver sección 11).

### Verificación del aviso por mail

Probado contra un servidor SMTP real que captura el mensaje entregado (no solo "el comando no dio error"), parseando el multipart y renderizando el HTML en un navegador. Verificado: mail completo en el caso OK; en el de falla, asunto `[VPS Backup] FALLO - bases` con el error concreto en el cuerpo y la base afectada marcada en rojo en la tabla; `MAIL_WHEN=fallas` no manda nada cuando está todo bien.

**Cuatro bugs encontrados en esa verificación, todos los cuales habrían llegado a producción:**

1. **`curl` no convierte LF a CRLF**, que es lo que exige SMTP. El servidor veía todo el cuerpo como **una sola línea** de 3546 bytes y respondía `500 Line too long`. Lo insidioso: una prueba con cuerpo corto **pasa** (esa línea única entra bajo el límite de 1000 bytes), así que solo aparece con un reporte real. Corregido con `--crlf`, más *dot-stuffing* para líneas que empiecen con punto.
2. **Los logs del mail acumulaban corridas de días anteriores**: se leía el archivo de log desde el primer `=== Inicio ===`, así que el mail crecía con todo el historial. Ahora se captura la salida de *esta* corrida y no se lee el log acumulado.
3. **Boundary MIME con un carácter acentuado** (`límite-...`): RFC 2046 exige ASCII puro, y los clientes no separaban las partes — el mail se habría visto roto.
4. **Una base que fallaba desaparecía de la tabla** en vez de mostrarse en rojo: se parseaban solo las líneas `... : OK (tam)` y no las `ERROR: <base>: ...`. Se habrían leído cinco filas verdes sin notar la que faltaba.

Además, `shellcheck` detectó que `local app="$1" cliente="$2" nombre="$cliente"` tomaba el `$cliente` del scope de afuera (bash expande el lado derecho antes de crear las locales) — funcionaba solo por accidente, porque el llamador tiene una variable con el mismo nombre.

### Bug corregido durante el despliegue

`backup-databases.sh` sincronizaba `daily` y `weekly` encadenados con `&&`. Como `/srv/backups/weekly` recién se crea el primer domingo, `rclone` fallaba con ese origen inexistente y la corrida quedaba marcada como fallida **aunque la subida de `daily` hubiera funcionado** (los archivos estaban en OneDrive, pero el script salía con código 1 — o sea, un mail de error de cron todos los días con el backup andando bien). Ahora cada subcarpeta se sube por separado y solo si existe.

Era el mismo tipo de bug que ya se había corregido en la rotación; no se detectó antes porque las pruebas nunca combinaron `RCLONE_REMOTE` configurado con `weekly/` ausente. Ese caso quedó agregado a las pruebas.

## 13. Convención: todo dato persistente va bajo `/srv/storage/`

🔴 **Regla para cualquier app del VPS, actual o futura: los archivos que persiste tienen que quedar bajo `/srv/storage/<app>/`.** El backup recorre ese árbol; lo que quede afuera no se respalda y nadie se entera hasta que hace falta.

Esto no era hipotético: **Vet-Admin tenía como default `STORAGE_ROOT_HOST=../storage/vet-admin`**, una ruta *relativa* que en el VPS resolvía a `/srv/docker/storage/vet-admin` — fuera del árbol de backup. Se corrigió el 28/08 (default ahora `/srv/storage/vetadmin`) antes de que hubiera archivos reales ahí. La base de Vet-Admin sigue siendo la otra excepción pendiente (volumen Docker).

### Y volvió a pasar: `gestionagricola` (21/10/2026) — resuelto el mismo día

Esta vez con datos reales de un cliente adentro, y durante casi seis semanas.

La app **Gestión Agrícola** (Compañía Agrícola Rivara, contenedor `gestionagricola`, levantada el 11/09) monta `/storage/gestionagricola → /data`. Esa ruta es `/storage` **en la raíz del sistema**, no `/srv/storage`:

```
drwxr-xr-x 3 root root 4096 Sep 11 08:56 /storage      <- directorio real, no un symlink
/storage/gestionagricola/gestionagricola.db            <- 2,0 MB
```

`backup-databases.sh` busca bajo `$STORAGE_ROOT` (`/srv/storage`) y `backup-storage.sh` sincroniza ese mismo árbol. **Un carácter de diferencia en la ruta y la base no se respaldó nunca.**

Lo que esto enseña sobre el esquema: el descubrimiento automático de bases es una buena propiedad, pero **solo descubre dentro del árbol que se le indica**. Un `.db` afuera no genera ningún aviso — el script no falla, el mail diario llega en verde, y todo parece correcto. El silencio es el modo de falla.

**Por eso la auditoría no puede partir de la documentación, sino de lo que Docker tiene montado de verdad:**

```bash
for c in $(docker ps --format '{{.Names}}'); do
  printf '\n== %s\n' "$c"
  docker inspect "$c" --format '{{range .Mounts}}   {{.Type}}  {{.Source}} -> {{.Destination}}{{"\n"}}{{end}}'
done
```

Conviene correrlo cada vez que se suma una app al VPS. Es la única forma de ver un dato persistente que quedó fuera del paraguas.

#### Cómo terminó

La app **no estaba en uso**: había quedado corriendo tras la migración de septiembre, cuando Monitoreos la reemplazó. Lo que se veía en los logs (`Cierre semanal: 414 pendiente(s) marcados`) era un trabajo automático interno, no gente usándola. Así que no se migró: se retiró.

1. `docker stop gestionagricola` — el cierre limpio consolidó el WAL en el `.db` (se verificó: después del stop ya no quedaban `-wal` ni `-shm`).
2. Snapshot con la API `.backup` + `PRAGMA integrity_check` → `ok`.
3. Se empaquetó todo —snapshot, archivos crudos y un `LEEME.txt` con el contexto— en:

   ```
   /srv/storage/_archivo/gestionagricola-2026-10-21.tar.gz     (274 KB)
   ```

4. Se corrió `backup-all.sh` a mano y se **verificó que llegó a OneDrive** con `backup-listar.sh storage _archivo`, *antes* de borrar nada.
5. Recién entonces: `docker rm`, `rm -rf /storage`, y el puerto 1008 quedó cerrado.

La imagen `rivara-gestionagricola:local` se conserva a propósito, por si en algún momento hace falta volver a levantarla; se saca con la limpieza general de imágenes viejas.

**Por qué el archivo está en `/srv/storage/_archivo/` y como `.tar.gz`:** bajo `/srv/storage` para que el sync nocturno lo mantenga cifrado en OneDrive, y comprimido en vez de un `.db` suelto para que el descubrimiento automático no lo tome como una base viva y lo liste todos los días en el mail.

Para recuperarlo:

```bash
tar xzf /srv/storage/_archivo/gestionagricola-2026-10-21.tar.gz -C /tmp
sqlite3 /tmp/gestionagricola-archivo/gestionagricola.db ".tables"
```

### Limpieza de copias manuales dentro del storage (21/10/2026)

La misma corrida mostró que `/srv/storage/monitoreos-rivara/` tenía tres `.db` que no eran bases de la app sino **copias manuales** que alguien dejó ahí:

```
monitoreos-rivara__antes-2026-10-01
monitoreos-rivara__backup-2026-10-07
monitoreos-rivara__backup-antes-de-emails
```

El descubrimiento automático no puede distinguirlas de una base viva, así que se respaldaban todos los días, se subían a OneDrive y aparecían en el mail. Backups de backups. Se borraron.

🔴 **Corolario de la convención: `/srv/storage` es para datos vivos, no para guardar copias.** Una copia manual ahí se multiplica —entra en los 7 diarios y los 4 semanales— y le resta legibilidad al informe diario, que es lo que permite notar un problema real. Si hace falta guardar algo a mano, va a `/srv/storage/_archivo/` y comprimido, como el caso de arriba.

### Volúmenes Docker que hoy quedan afuera

La misma auditoría del 21/10 mostró estos volúmenes nombrados, ninguno bajo `/srv/storage` ni listado en `NAMED_VOLUME_DBS`:

| Volumen | Contenido | Si se pierde |
|---|---|---|
| `evolution_instances` | Sesión de WhatsApp vinculada | Hay que volver a escanear el QR |
| `evolution_pg` | Postgres de Evolution API | Historial de la pasarela |
| `evolution_redis` | Caché | Nada, se regenera |
| `filebrowser_config`, `filebrowser_database` | Usuarios y config de File Browser | Se reconfigura a mano |
| `cloudbeaver_..._workspace` | Conexiones guardadas de CloudBeaver | Se recrean |
| (anónimos de `mail`) | `/etc/postfix`, claves OpenDKIM, cola | El envío va por Mailgun; las claves no se usan |

Ninguno es irreemplazable, a diferencia de una base de cliente. El de más valor es `evolution_instances`, y su costo de pérdida es volver a vincular el teléfono. **Se deja consciente­mente afuera**, no por olvido — queda acá anotado para que la próxima auditoría no lo encuentre como sorpresa.

## 14. Estado de verificación

Los scripts se probaron de punta a punta contra un árbol que imita la estructura real del VPS, con `sqlite3` y `rclone` reales (no se corrieron contra el VPS real desde la sesión que los escribió). Casos verificados:

**Bases** (`backup-databases.sh`):
- Las 5 bases (2 de Kinetic, 2 de Facturacion-Web, 1 de Vet-Admin en volumen Docker) se respaldan correctamente.
- **Un backup restaurado conserva todos los datos** e `integrity_check` da `ok` — incluido un dato escrito con la base en **modo WAL**, que es el caso que motiva no usar `cp`.
- Una base corrupta se detecta, se reporta como `ERROR`, y **bloquea la rotación** (no borra backups buenos).
- Una base faltante se reporta sin cortar el backup de las demás.
- La rotación deja exactamente 7 diarios, conservando los más recientes.
- La promoción semanal copia el backup del día a `weekly/`.
- Una empresa nueva aparece en el backup sin editar el script.

**Archivos** (`backup-storage.sh`):
- Captura `Consultorio.xlsx` en la raíz del slug, nombres de carpeta y archivo **con espacios** (`Backup ART Google Drive`), y las subcarpetas anidadas de `drive-sync/`.
- Excluye las bases (0 archivos `.db` en el destino).
- **Un borrado y una sobrescritura quedan recuperables** en `archivo/<fecha>/` con su contenido original.
- La purga de archivos viejos respeta la retención y **no toca directorios que no tengan formato de fecha**.
- Copia local y externa funcionan por separado y en conjunto.

**Configuración** (`backup-config.sh`):
- Captura los `.env` de cada cliente, el secreto de Mailgun, sitios de Nginx, `.htpasswd` y el estado del sistema.
- El tarball queda con permisos `600`.
- Rotación y subida al destino externo verificadas.

Los tres pasan `shellcheck -S warning` sin advertencias.

## Ver también

- [`servidor-base.md`](servidor-base.md) — estructura general del VPS.
- [`../plan-multiempresa-y-backups.md`](../plan-multiempresa-y-backups.md) — plan general (sección 6 apunta acá).
- [`../proyectos/kinetic.md`](../proyectos/kinetic.md) / [`../proyectos/facturacion-web.md`](../proyectos/facturacion-web.md) / [`../proyectos/vet-admin.md`](../proyectos/vet-admin.md).
