# Mudanza de AWS a Oracle Cloud (Always Free)

Esta guía cambia el servidor (EC2 + RDS) por **una sola máquina gratuita de Oracle Cloud** con Ubuntu. En esa máquina corren MySQL, la API y Caddy. El dominio sigue siendo `vehiculos-juan.duckdns.org`, así que **la página (GitHub Pages) y el firmware del ESP32 no cambian**.

```
Antes:  Cliente ─HTTPS/WSS─► Caddy ─► Uvicorn (EC2 Windows) ─► RDS MySQL
Ahora:  Cliente ─HTTPS/WSS─► Caddy ─► Uvicorn ─► MySQL        (todo en la VM de Oracle)
```

| Archivo | Para qué sirve |
|---|---|
| `app/db/respaldo.py` | Respaldo completo de la base (estructura, datos y procedimientos) sin necesitar mysqldump |
| `deploy/linux/instalar_servidor.sh` | Instala todo en Ubuntu: MySQL, Python, Caddy, firewall y servicio |
| `deploy/linux/restaurar_base.sh` | Carga un respaldo en el MySQL del servidor y lo comprueba |
| `deploy/linux/duckdns.sh` | Apunta el dominio a la VM y lo mantiene al día cada 5 minutos |
| `deploy/linux/actualizar_servidor.sh` | Equivale a `actualizar_servidor.ps1` (git, dependencias, reinicio y comprobación) |
| `deploy/linux/vehiculo-api.service` · `Caddyfile` | Plantillas que usa el instalador |

> **Dos cosas que NO se pueden perder:** el respaldo de la base y el `.env` del EC2. El `.env` trae `TOKEN_SECRETO`: de él dependen la credencial del ESP32, las sesiones y los tokens de invitado. Si cambia, hay que generar otra credencial al ESP32 (Inventario › Dispositivo) y actualizar `secretos.h`.

---

## Fase 0 · Hoy mismo: respaldo de seguridad (en AWS)

1. Sube este código a GitHub desde tu PC (`git push` del repositorio de la API).
2. Entra al EC2 por escritorio remoto y abre PowerShell **como Administrador**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\actualizar_servidor.ps1
   cd C:\vehiculo_oit
   .\.venv\Scripts\python.exe -m app.db.respaldo crear
   ```
   Esto crea `C:\vehiculo_oit\respaldos\vehiculo_iot_<fecha>.sql` y muestra cuántas filas tiene cada tabla. La API sigue funcionando mientras tanto.
3. Copia a tu PC (copiar y pegar por el escritorio remoto) estos dos archivos:
   - `C:\vehiculo_oit\respaldos\vehiculo_iot_<fecha>.sql`
   - `C:\vehiculo_oit\.env`

   Guárdalos en una carpeta privada **fuera de OneDrive compartido y fuera de git**. Contienen todos los datos y los secretos.
4. Para gastar menos crédito, apaga en la consola de AWS lo que no estés usando. Detener el EC2 no borra nada. RDS se puede detener hasta 7 días; después AWS lo vuelve a encender solo.

## Fase 1 · Crear la cuenta y la máquina en Oracle

1. Entra a <https://www.oracle.com/cloud/free/> y elige **Start for free**.
   - Te pedirán correo, teléfono y una tarjeta. La tarjeta solo verifica tu identidad; los recursos *Always Free* no se cobran.
   - **Región de origen (Home Region):** elige una cercana, como *Mexico Central (Querétaro)* o *Mexico Northeast (Monterrey)*. **No se puede cambiar después.**
2. En la consola abre **☰ → Compute → Instances → Create instance**:
   - **Name:** `vehiculos-iot`.
   - **Image:** *Change image* → **Canonical Ubuntu 24.04**.
   - **Shape:** *Change shape* → *Ampere* → **VM.Standard.A1.Flex**, con **1 OCPU y 6 GB**. Debe decir *Always Free-eligible*.
     - Si aparece *Out of capacity*, prueba más tarde, en otro *Availability Domain*, o usa **VM.Standard.E2.1.Micro** (AMD, 1 GB). El instalador agrega memoria swap en ese caso.
   - **Networking:** crea una VCN nueva con subred **pública** y deja marcado **Assign a public IPv4 address**.
   - **SSH keys:** *Generate a key pair for me* → **Save private key**. Sin ese archivo no puedes entrar a la máquina.
   - Pulsa **Create** y copia la **Public IP address** cuando la instancia esté *Running*.
3. **Abre los puertos 80 y 443** en la red de Oracle:
   - Ve a **Networking → Virtual cloud networks → (tu VCN) → Subnets → subred pública → Security → Default Security List**.
   - En **Add Ingress Rules**, agrega dos reglas, una con *Destination port* `80` y otra con `443`. En ambas pon *Source CIDR* `0.0.0.0/0` e *IP Protocol* `TCP`.
   - El puerto 22 (SSH) ya viene abierto. **No abras el 3306 ni el 8000.**
4. **Importante, recuperación de máquinas inactivas:** Oracle puede reclamar instancias *Always Free* que pasen 7 días casi sin uso de CPU, red y memoria. Para evitarlo puedes pasar la cuenta a **Pay As You Go**: lo *Always Free* sigue sin costo y solo se cobraría lo que exceda el límite. Si lo haces, crea un presupuesto con alerta (Billing → Budgets).

## Fase 2 · Instalar la API en la máquina

En tu PC (PowerShell), guarda la llave y protégela. OpenSSH rechaza llaves con permisos abiertos:

```powershell
mkdir $env:USERPROFILE\.ssh -Force
move $env:USERPROFILE\Downloads\ssh-key-*.key $env:USERPROFILE\.ssh\oracle_vehiculos.key
icacls "$env:USERPROFILE\.ssh\oracle_vehiculos.key" /inheritance:r /grant:r "$($env:USERNAME):R"
ssh -i "$env:USERPROFILE\.ssh\oracle_vehiculos.key" ubuntu@<IP_PUBLICA>
```

Dentro de la máquina:

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/JuanArmando30/Examen_IoT_T2.git ~/vehiculo_iot
mkdir -p ~/vehiculo_iot/respaldos
exit
```

De vuelta en tu PC, sube el `.env` y el respaldo:

```powershell
$K = "$env:USERPROFILE\.ssh\oracle_vehiculos.key"
scp -i $K "C:\ruta\privada\.env" ubuntu@<IP_PUBLICA>:vehiculo_iot/.env
scp -i $K "C:\ruta\privada\vehiculo_iot_<fecha>.sql" ubuntu@<IP_PUBLICA>:vehiculo_iot/respaldos/
```

Otra vez dentro de la máquina (`ssh ...`):

```bash
cd ~/vehiculo_iot
sudo bash deploy/linux/instalar_servidor.sh
```

El instalador tarda unos minutos. Al final la API responde en `127.0.0.1:8000`, todavía con la base vacía.

- Cambia en el `.env` **solo** `DB_HOST`, `DB_PORT`, `DB_USER` y `DB_PASSWORD`, para usar el MySQL local con una cuenta `vehiculos` y una contraseña nueva aleatoria.
- Guarda el `.env` original como `.env.aws`.
- `TOKEN_SECRETO`, `CORS_ORIGINS` y lo demás quedan igual.

## Fase 3 · Cambio definitivo (la API se detiene unos minutos)

Hazlo de una sola vez, para que no se pierda nada de lo que pase entre el respaldo y el cambio.

1. **En el EC2** (PowerShell como Administrador), detén la API para congelar los datos y haz el respaldo final:
   ```powershell
   Disable-ScheduledTask -TaskName VehiculoAPI | Out-Null
   Stop-ScheduledTask -TaskName VehiculoAPI
   Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -like "*uvicorn*app.main*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
   cd C:\vehiculo_oit
   .\.venv\Scripts\python.exe -m app.db.respaldo crear
   ```
2. Copia ese `.sql` nuevo a tu PC y súbelo con `scp` a `vehiculo_iot/respaldos/`, igual que antes.
3. **En la máquina de Oracle**, restaura el respaldo. El script pide escribir `SI`, detiene la API, carga la base, compara tablas, filas y procedimientos, y la vuelve a arrancar:
   ```bash
   cd ~/vehiculo_iot
   bash deploy/linux/restaurar_base.sh respaldos/vehiculo_iot_<fecha>.sql
   ```
   Debe terminar con `✓ Coincide con el respaldo.` y `{"estado":"ok"}`.
4. **Migraciones pendientes:** si `migrar estado` muestra pendientes (por ejemplo V015–V017), aplícalas aquí. El propio archivo `.sql` sirve de respaldo, así que no hace falta un snapshot de RDS.
   ```bash
   .venv/bin/python -m app.db.migrar probar
   .venv/bin/python -m app.db.migrar aplicar --respaldo respaldos/vehiculo_iot_<fecha>.sql
   sudo systemctl restart vehiculo-api
   ```
5. **Apunta el dominio a Oracle.** El script pide el token de DuckDNS (está en duckdns.org al iniciar sesión):
   ```bash
   sudo bash deploy/linux/duckdns.sh
   ```
   El cambio tarda de 1 a 5 minutos en verse, y Caddy obtiene solo el certificado HTTPS. Si en el EC2 tenías algo que actualizaba DuckDNS, desactívalo para que no regrese la IP vieja.
6. **Comprueba:**
   - `https://vehiculos-juan.duckdns.org/health/db` debe responder `{"estado":"ok"}`.
   - Abre la página de GitHub Pages con **Ctrl+F5** e inicia sesión como administrador. Revisa Inventario, Bitácora y el modo invitado.
   - Reinicia el ESP32 (desconectar y conectar) para que resuelva la IP nueva. Debe decir `[WSS] CONECTADO` con su misma credencial.
7. **Cuando todo funcione**, detén el EC2 y la instancia de RDS en la consola de AWS. No los borres hasta llevar unos días sin problemas, aunque el laboratorio terminará cerrándolos.

## Día a día en el servidor nuevo

| Quiero… | Comando (dentro de la máquina) |
|---|---|
| Publicar cambios de GitHub | `bash ~/vehiculo_iot/deploy/linux/actualizar_servidor.sh` |
| Retirar la transición (Etapa 9) | `bash ~/vehiculo_iot/deploy/linux/actualizar_servidor.sh --transicion cerrar` |
| Ver los registros de la API | `journalctl -u vehiculo-api -f` |
| Reiniciar la API / Caddy | `sudo systemctl restart vehiculo-api` / `sudo systemctl restart caddy` |
| Estado de todo | `systemctl status vehiculo-api caddy mysql` |
| Respaldo de la base | `cd ~/vehiculo_iot && .venv/bin/python -m app.db.respaldo crear` |
| Migraciones | `.venv/bin/python -m app.db.migrar estado` · `probar` · `aplicar --respaldo respaldos/<archivo>.sql` |
| Forzar la IP en DuckDNS | `sudo vehiculo-duckdns actualizar` |

Saca de vez en cuando un respaldo y bájalo a tu PC con `scp`, porque la máquina gratuita no tiene copias automáticas:

```powershell
scp -i $K "ubuntu@<IP_PUBLICA>:vehiculo_iot/respaldos/*.sql" C:\ruta\privada\
```

## Problemas frecuentes

| Síntoma | Causa probable y solución |
|---|---|
| `ssh` dice *UNPROTECTED PRIVATE KEY FILE* | Repite el `icacls` de la Fase 2 |
| `https://…` no abre pero `curl http://127.0.0.1:8000/health` sí (dentro de la VM) | Faltan las reglas 80/443 en la Security List de Oracle, o DuckDNS aún apunta a la IP vieja (`sudo vehiculo-duckdns actualizar`). Ver `journalctl -u caddy -n 50` |
| `/health/db` responde 503 | MySQL detenido (`sudo systemctl status mysql`) o datos de la base mal escritos en el `.env` |
| El ESP32 no conecta | Reinícialo. Si dice credencial inválida, el `TOKEN_SECRETO` del `.env` no es el del EC2: copia el valor original de `.env.aws` y reinicia la API |
| La instancia desapareció o se detuvo sola | Oracle la reclamó por inactividad (Fase 1, punto 4). Crea otra y repite las Fases 2 y 3 con tu último respaldo |
