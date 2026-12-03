# Migrar a un laboratorio nuevo de AWS (EC2 Windows + RDS)

Esta guía rehace el servidor en una cuenta de laboratorio nueva con la misma arquitectura:

```
Cliente ──HTTPS/WSS (443)──► Caddy ──► Uvicorn (127.0.0.1:8000) ──► Amazon RDS (3306)
                          └─────── Amazon EC2 (Windows Server) ───────┘
```

El dominio sigue siendo `vehiculos-juan.duckdns.org`. Si además conservas el `.env` (con su `TOKEN_SECRETO`) y los datos, **la página de GitHub Pages y el ESP32 no se tocan**: usuarios, unidades, credencial del ESP32 y bitácora siguen igual.

| Herramienta | Para qué |
|---|---|
| `python -m app.db.respaldo crear` | Respaldo completo de RDS a un `.sql` (tablas, datos y procedimientos) |
| `python -m app.db.respaldo restaurar <archivo>` | Carga ese `.sql` en el RDS nuevo, sin instalar MySQL en el servidor |
| `deploy\windows\instalar_servidor.ps1` | Prepara el EC2 nuevo: entorno de Python, Caddy, firewall y las tareas `VehiculoAPI` y `VehiculoCaddy` |
| `deploy\actualizar_servidor.ps1` | El de siempre: baja cambios de GitHub y reinicia |

---

## Fase 0 · En el laboratorio VIEJO: sacar los datos

Hazlo antes de que el laboratorio viejo se bloquee.

1. **En tu PC**, sube el código a GitHub. Esta versión trae `respaldo.py` y los scripts nuevos.
2. **En el EC2 viejo**, abre PowerShell como Administrador y ejecuta:
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\actualizar_servidor.ps1
   cd C:\vehiculo_oit
   .\.venv\Scripts\python.exe -m app.db.respaldo crear
   ```
   Muestra cuántas filas tiene cada tabla y crea `C:\vehiculo_oit\respaldos\vehiculo_iot_<fecha>.sql`.
3. **Copia a tu PC** dos archivos, con copiar y pegar por el escritorio remoto. Guárdalos en una carpeta privada, nunca en git:
   - `C:\vehiculo_oit\respaldos\vehiculo_iot_<fecha>.sql`: todos los datos.
   - `C:\vehiculo_oit\.env`: trae `TOKEN_SECRETO`, del que dependen la credencial del ESP32 y las sesiones.

> Si en el laboratorio viejo se sigue usando la API después de este respaldo, esos cambios no pasarán al nuevo. Lo ideal es hacer el respaldo justo antes de cambiar el dominio en la Fase 4. Puedes repetir el paso 2 cuantas veces quieras.

## Fase 1 · En el laboratorio NUEVO: red y base de datos

Abre el laboratorio (**Start Lab**, espera el punto verde) y entra a la consola de AWS. Crea todo **en la misma región**: normalmente *us-east-1, N. Virginia*.

### 1.1 Grupos de seguridad

Ve a **EC2 → Security Groups → Create security group** y crea dos:

| Nombre | Reglas de entrada (*Inbound rules*) |
|---|---|
| `sg-web-vehiculos` | **RDP** (3389) desde *My IP* · **HTTP** (80) desde *Anywhere-IPv4* · **HTTPS** (443) desde *Anywhere-IPv4* |
| `sg-rds-vehiculos` | **MYSQL/Aurora** (3306) con *Source* = el grupo `sg-web-vehiculos` (escribe `sg-` y elígelo) |

No abras el 8000 ni el 3306 a internet.

### 1.2 Base de datos RDS (tarda de 5 a 15 minutos; créala primero)

Ve a **Aurora and RDS → Databases → Create database** y configura:

**Motor y plantilla**
- **Standard create** → **MySQL**.
- **Engine version:** la más reciente de **MySQL 8.4**. La anterior era la 8.4.9.
- **Templates:** *Free tier*; si no aparece, *Dev/Test*.
- **Availability:** *Single-AZ*.

**Identidad y credenciales**
- **DB instance identifier:** `vehiculos-iot-db`.
- **Master username:** `admin`.
- **Credentials management:** *Self managed* con una contraseña nueva. **Anótala.**

**Capacidad**
- **Instance class:** `db.t3.micro` o `db.t4g.micro`.
- **Storage:** gp3 o gp2 de **20 GiB**, y desmarca *Enable storage autoscaling*.

**Conectividad**
- *Don't connect to an EC2 compute resource*, con la VPC por defecto.
- **Public access: No**.
- **VPC security group:** *Choose existing* → `sg-rds-vehiculos`. Quita `default`.

**Monitoreo** (en el laboratorio crear un rol da error)
- Desactiva *Enhanced Monitoring*.
- Desactiva *Performance Insights* si aparece.

**Additional configuration → Initial database name:** `vehiculo_iot`
- ⚠️ Debe ser **igual** al `DB_NAME` de tu `.env`. Si olvidas este campo, mira la sección de problemas.
- Puedes dejar *Backup retention* en 1 día y desmarcar *Enable deletion protection*.

Pulsa **Create database**. Cuando quede *Available*, copia el **Endpoint**, que se ve como `vehiculos-iot-db.xxxx.us-east-1.rds.amazonaws.com`.

## Fase 2 · En el laboratorio NUEVO: el servidor EC2

### 2.1 Crear la instancia

Ve a **EC2 → Instances → Launch instances** y configura:
- **Name:** `WebServer-vehiculos`.
- **AMI:** *Microsoft Windows Server 2022 Base*. La 2025 también sirve.
- **Instance type:**
  - `t3.small` (2 GB) gasta menos;
  - `t3.medium` (4 GB) va más fluido por escritorio remoto.
- **Key pair:** crea una nueva (`vehiculos-key`, tipo RSA, `.pem`) **o** usa `vockey`. La llave de `vockey` se descarga en la página del laboratorio, en *AWS Details → Download PEM*. Guarda el `.pem`.
- **Network settings:** VPC por defecto, *Auto-assign public IP: Enable* y *Select existing security group* → `sg-web-vehiculos`.
- **Storage:** 30 GiB gp3.

Pulsa **Launch instance**.

### 2.2 IP fija (Elastic IP)

1. Ve a **EC2 → Elastic IPs → Allocate Elastic IP address → Allocate**.
2. Selecciónala y elige **Actions → Associate Elastic IP address** → tu instancia → **Associate**.
3. Anota la IP. Es la que irá en DuckDNS y **no cambia** aunque apagues y prendas la instancia.

### 2.3 Entrar por escritorio remoto

1. Selecciona la instancia → **Connect → RDP client → Get password**.
2. Sube el `.pem` y pulsa **Decrypt password**.
3. Descarga el archivo de escritorio remoto y entra como `Administrator` con esa contraseña. Una instancia Windows recién creada tarda unos 4 minutos en dejar sacar la contraseña.

### 2.4 Instalar Python y Git (una sola vez)

Dentro del servidor, abre Edge:
- **Python:** descarga el instalador de Windows de 64 bits desde <https://www.python.org/downloads/>. Elige **Customize installation** y marca **Add python.exe to PATH** y **Install Python for all users**.
- **Git:** descárgalo de <https://git-scm.com/download/win> e instálalo con las opciones por defecto.

Cierra PowerShell y ábrelo otra vez **como Administrador** para que reconozca `python` y `git`.

### 2.5 Código, `.env` y respaldo

```powershell
git clone https://github.com/JuanArmando30/Examen_IoT_T2.git C:\vehiculo_oit
mkdir C:\vehiculo_oit\respaldos
```

Copia desde tu PC (copiar y pegar por el escritorio remoto):
- el `.env` → `C:\vehiculo_oit\.env`;
- el `.sql` → `C:\vehiculo_oit\respaldos\`.

Abre el `.env` con el Bloc de notas (`notepad C:\vehiculo_oit\.env`) y cambia **solo** estas líneas:

```
DB_HOST=<Endpoint del RDS nuevo>
DB_PORT=3306
DB_NAME=vehiculo_iot
DB_USER=admin
DB_PASSWORD=<la contraseña del RDS nuevo>
```

- Si existen `DB_MIGRA_USER` y `DB_MIGRA_PASSWORD`, ponles también `admin` y la contraseña nueva, o bórralas.
- **No cambies `TOKEN_SECRETO`** ni lo demás. `CORS_ORIGINS` y las variables de transición se quedan como estaban.

### 2.6 Instalar

```powershell
powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\instalar_servidor.ps1
```

Crea `.venv`, prueba la conexión al RDS, descarga Caddy en `C:\caddy`, abre 80 y 443 en el firewall de Windows y registra las tareas **VehiculoAPI** y **VehiculoCaddy**. Ambas arrancan con Windows y se reinician solas si fallan. Debe terminar con `OK /health responde`.

### 2.7 Cargar los datos en el RDS nuevo

```powershell
cd C:\vehiculo_oit
.\.venv\Scripts\python.exe -m app.db.respaldo restaurar respaldos\vehiculo_iot_<fecha>.sql
```

Escribe `vehiculo_iot` para confirmar. Debe terminar con **`✓ Coincide con el respaldo.`**

Después revisa las migraciones:

```powershell
.\.venv\Scripts\python.exe -m app.db.migrar estado
```

Si aparecen **pendientes** (por ejemplo V015, V016 o V017), aplícalas. El `.sql` sirve como respaldo:

```powershell
.\.venv\Scripts\python.exe -m app.db.migrar probar
.\.venv\Scripts\python.exe -m app.db.migrar aplicar --respaldo respaldos\vehiculo_iot_<fecha>.sql
```

Al final reinicia y comprueba con el script de siempre:

```powershell
powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\actualizar_servidor.ps1
```

## Fase 3 · Apuntar el dominio al servidor nuevo

1. Entra a <https://www.duckdns.org>. En el renglón **vehiculos-juan**, escribe la **Elastic IP** en *current ip* y pulsa **update ip**.
2. Espera de 1 a 5 minutos y compruébalo en el EC2:
   ```powershell
   Resolve-DnsName vehiculos-juan.duckdns.org -Type A
   ```
3. Caddy obtiene solo el certificado. En `C:\caddy\caddy.log` debe aparecer *certificate obtained successfully*. Si tarda, reinícialo:
   ```powershell
   Stop-ScheduledTask VehiculoCaddy; Start-ScheduledTask VehiculoCaddy
   ```
4. Abre `https://vehiculos-juan.duckdns.org/health/db` (debe responder `{"estado":"ok"}`) y `https://vehiculos-juan.duckdns.org/docs`.
5. Diagnóstico completo:
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\diagnostico_servidor.ps1
   ```

## Fase 4 · Comprobar el proyecto completo

- **Página:** abre GitHub Pages con **Ctrl+F5** e inicia sesión con tu cuenta de administrador de siempre. Revisa Inventario, Bitácora, Monitoreo y el modo invitado.
- **ESP32:** desconéctalo y conéctalo. En el monitor serie debe decir `[WSS] Con credencial de dispositivo.` y luego `[WSS] CONECTADO al canal del vehiculo.`. No hay que cambiar `secretos.h`.
- **Laboratorio viejo:** cuando todo funcione, detén ahí el EC2 y el RDS (o deja que el laboratorio venza).

## Cuidar el crédito del laboratorio nuevo

- Lo que más gasta es el EC2 Windows encendido y el RDS. Si no vas a usar el proyecto por días, detén los dos.
- Al volver a encenderlos, la Elastic IP sigue igual y las tareas arrancan solas.
- Un RDS detenido se vuelve a encender solo a los 7 días.
- Saca un respaldo de vez en cuando (`python -m app.db.respaldo crear`) y bájalo a tu PC. Así, si este laboratorio también se acaba, repites esta guía desde la Fase 1.

## Problemas frecuentes

| Síntoma | Solución |
|---|---|
| `instalar_servidor.ps1` dice que Python no está | Reinstálalo marcando *Add python.exe to PATH* e *Install for all users*, y abre otra ventana de PowerShell como Administrador |
| Paso 3 del instalador: no conecta a la base | El RDS aún no está *Available*, la regla 3306 de `sg-rds-vehiculos` no tiene como origen `sg-web-vehiculos`, o `DB_HOST`/`DB_PASSWORD` están mal escritos |
| `restaurar` dice *Unknown database 'vehiculo_iot'* | Olvidaste *Initial database name*. Créala con el comando de abajo y repite `restaurar` |
| `restaurar` dice que la base ya tiene tablas | Ya restauraste antes. Si quieres repetirlo, agrega `--reemplazar` |
| `https://…` no abre, pero `http://127.0.0.1:8000/health` sí (dentro del EC2) | DuckDNS aún apunta a la IP vieja, o faltan las reglas 80/443 en `sg-web-vehiculos`. Revisa `C:\caddy\caddy.log` |
| El ESP32 dice credencial inválida | El `TOKEN_SECRETO` del `.env` no es el del servidor viejo: copia el original y reinicia con `actualizar_servidor.ps1` |
| La página dice error de red o CORS | `CORS_ORIGINS` del `.env` debe ser el mismo de antes (la dirección de GitHub Pages) |

Crear la base si olvidaste *Initial database name* (en `C:\vehiculo_oit`):

```powershell
.\.venv\Scripts\python.exe -c "import mysql.connector as m; from app.core.config import Settings as S; c=S.from_env(); x=m.connect(host=c.db_host,port=c.db_port,user=c.db_user,password=c.db_password); x.cursor().execute('CREATE DATABASE IF NOT EXISTS '+c.db_name+' CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci'); print('base creada:', c.db_name)"
```
