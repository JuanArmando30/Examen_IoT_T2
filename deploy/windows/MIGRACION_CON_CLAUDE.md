# Migración al laboratorio nuevo de AWS — manual para Claude (app de escritorio, control de la computadora)

> **Para Juan (cómo usar este archivo):** abre la app de escritorio de Claude, activa el control de la computadora y el navegador, empieza una conversación nueva y escribe:
>
> *«Lee `C:\Users\Juana\OneDrive\Documentos\9no Semestre\Implementación De Soluciones IoT\Proyecto Excavadora IoT\backend\deploy\windows\MIGRACION_CON_CLAUDE.md` y hazme la migración siguiendo sus reglas. Yo estoy aquí para iniciar sesión y escribir las contraseñas.»*
>
> Quédate frente a la computadora: Claude te pedirá que inicies sesión (AWS Academy y DuckDNS), que escribas las contraseñas y que confirmes antes de los pasos importantes.

---

## 1. Contexto (para Claude)

Eres el asistente que ejecuta la migración. Esta sesión no conoce conversaciones anteriores: todo lo necesario está aquí y en la guía detallada **`MIGRAR_LABORATORIO.md`** (misma carpeta), que es la fuente de los pasos de consola. Este archivo agrega el orden, las reglas y los puntos de control.

**Proyecto:** excavadora IoT. Página web en GitHub Pages → API FastAPI en un EC2 Windows (Caddy da HTTPS/WSS) → base MySQL en Amazon RDS. Una ESP32 se conecta por WSS.

```
Página (GitHub Pages) ─HTTPS/WSS 443─► Caddy ─► Uvicorn 127.0.0.1:8000 ─► RDS MySQL 3306
ESP32 ─────────────────WSS 443────────┘        (EC2 Windows Server)
```

| Dato | Valor |
|---|---|
| Dominio (no cambia) | `vehiculos-juan.duckdns.org` (DuckDNS) |
| IP actual del dominio (laboratorio viejo) | `34.193.82.50`. Al 7-dic-2026 el servidor **no responde**: el laboratorio viejo parece apagado o vencido |
| Repositorio del backend | `https://github.com/JuanArmando30/Examen_IoT_T2.git` (rama `main`) |
| Página (no se toca) | `https://juanarmando30.github.io/control-iot-excavadora/` |
| Carpeta del backend en esta PC | `C:\Users\Juana\OneDrive\Documentos\9no Semestre\Implementación De Soluciones IoT\Proyecto Excavadora IoT\backend` |
| Respaldo de datos en esta PC | `...\Proyecto Excavadora IoT\backend\respaldos\vehiculo_iot_20261203_183614.sql` (3-dic-2026) |
| En el EC2 nuevo | proyecto en `C:\vehiculo_oit`, Caddy en `C:\caddy`, tareas programadas `VehiculoAPI` y `VehiculoCaddy` |
| Región AWS | `us-east-1` (N. Virginia) |
| Nombres de recursos | `sg-web-vehiculos`, `sg-rds-vehiculos`, `vehiculos-iot-db`, `WebServer-vehiculos`, base `vehiculo_iot` |
| Variables del `.env` | `DB_HOST DB_PORT DB_NAME DB_USER DB_PASSWORD API_KEY_OPERADOR API_KEY_ADMIN CONTROL_ABIERTO CORS_ORIGINS TOKEN_SECRETO TOKEN_ACCESO_MIN TOKEN_RENOVACION_DIAS LECTURA_ABIERTA WS_ABIERTO CLAVE_API_HABILITADA GEMINI_API_KEY` (y quizá `DB_MIGRA_USER DB_MIGRA_PASSWORD`) |

**Herramientas preparadas** (en `Proyecto Excavadora IoT\backend\deploy\`):

| Archivo | Dónde se ejecuta | Para qué |
|---|---|---|
| `windows\configurar_env.ps1` | EC2 | Cambia en el `.env` solo la conexión al RDS (y opcionalmente `GEMINI_API_KEY`), **pidiendo las contraseñas ocultas** |
| `windows\instalar_servidor.ps1` | EC2 | `.venv`, Caddy, firewall, tareas programadas y comprobación |
| `python -m app.db.respaldo restaurar <archivo>` | EC2 | Carga el `.sql` en el RDS nuevo |
| `python -m app.db.migrar estado / probar / aplicar` | EC2 | Migraciones pendientes |
| `actualizar_servidor.ps1` | EC2 | Baja cambios de GitHub y reinicia |
| `verificar_migracion.ps1` | Esta PC | Comprueba DNS, HTTPS, base, versión de la API, CORS y WSS desde fuera |

## 2. Reglas (obligatorias)

1. **Secretos.** Nunca escribas en el chat, en archivos de registro ni en capturas que compartas: contraseñas (RDS, Administrator del EC2), `TOKEN_SECRETO`, claves de API, clave de Gemini, token de DuckDNS, credenciales de AWS ni el contenido del `.pem`.
   - Las contraseñas las **escribe Juan**.
   - Para el `.env` usa `configurar_env.ps1`, que las pide ocultas. **No abras el `.env` en el Bloc de notas.**
   - Si un secreto aparece en pantalla, no lo repitas.
2. **Datos personales.** El `.sql` y el `.env` solo viajan de esta PC al EC2 por el escritorio remoto (copiar y pegar). Nunca:
   - a git ni a otro servicio;
   - abrir el `.sql` ni mostrar su contenido.
3. **Pide confirmación a Juan antes de:**
   - crear los recursos del laboratorio nuevo (una sola confirmación con la lista de la Fase 2);
   - cambiar la IP en DuckDNS;
   - usar `restaurar --reemplazar`;
   - `migrar aplicar`;
   - detener o borrar cualquier cosa del laboratorio viejo;
   - el Plan B (MySQL dentro del EC2).
4. **Sin cambios de código.**
   - No edites el código del proyecto.
   - No hagas commit ni push salvo que Juan te lo pida explícitamente.
   - Si un script del proyecto falla de una forma que no está en la tabla de problemas, detente y repórtalo con el mensaje exacto.
5. **Migraciones.** `migrar aplicar` solo con `--respaldo <archivo>` y después de un `migrar probar` correcto.
6. **Inicios de sesión.** En AWS Academy, DuckDNS y cualquier pantalla de login o MFA, **detente y pide a Juan** que inicie sesión.
7. **Registro de avance.** Al terminar cada fase, agrega unas líneas a `...\Proyecto Excavadora IoT\backend\diagnostico\migracion_<AAAAMMDD>.md` (esa carpeta está fuera de git): qué se hizo y los identificadores **no secretos** (endpoint del RDS, Elastic IP, ID de la instancia, IDs de los grupos). Si la sesión se corta, retoma desde ahí.
8. **Herramientas.**
   - Navegador: consola de AWS, página de AWS Academy y DuckDNS.
   - Control de la computadora: el **Escritorio remoto** (`mstsc`), el Explorador de archivos y PowerShell de esta PC.
   - Dentro del EC2 trabaja en **PowerShell como Administrador**.

## 3. Fases

### Fase 0 · Preparación (en esta PC, con Juan)

1. Pregunta a Juan y anota las respuestas en el registro:
   - **¿El laboratorio viejo todavía se puede encender?** Al 7-dic no responde.
   - **¿Dónde está la copia del `.env` del servidor viejo?** La guía pedía guardarla en una carpeta privada. Es crítico: trae el `TOKEN_SECRETO`.
   - **¿Tiene ya una clave de Gemini?** Es opcional y se saca gratis en <https://aistudio.google.com/apikey>.
2. **Datos de origen.** Decide con Juan:
   - **Laboratorio viejo disponible:** sigue la *Fase 0* de `MIGRAR_LABORATORIO.md`. Así sale un `.sql` nuevo y se copia el `.env`. Es lo mejor, porque no se pierde nada posterior al 3-dic.
   - **No disponible:** usa `respaldos\vehiculo_iot_20261203_183614.sql`. Avisa a Juan que se pierden los cambios hechos en la base después del 3-dic (bitácora, reservas, etc.).
   - **No hay copia del `.env`:** se usará `configurar_env.ps1 -Nuevo` (ver «Contingencia: sin `.env` viejo»). Explícale las consecuencias y pide su visto bueno.
3. **Herramientas en GitHub.** `configurar_env.ps1`, `verificar_migracion.ps1` y este manual pueden no estar aún en GitHub; compruébalo con `git status` en la carpeta del backend.
   - Pregunta a Juan si quiere subirlos antes (él hace el push o te lo pide).
   - Si no, copiarás `configurar_env.ps1` al EC2 junto con el `.env` y el `.sql` (Fase 3, paso 3).

### Fase 1 · Entrar al laboratorio nuevo

1. Pide a Juan que entre a AWS Academy, abra el Learner Lab y pulse **Start Lab**. Espera el punto verde y entra a la consola con **AWS**.
2. Comprueba que la región arriba a la derecha sea **N. Virginia (us-east-1)**.

### Fase 2 · Red y base de datos (con confirmación)

Muestra a Juan esta lista y pide **una** confirmación antes de crear:
- 2 grupos de seguridad;
- 1 RDS MySQL `db.t3.micro` de 20 GiB;
- 1 EC2 Windows `t3.medium` (o `t3.small`) de 30 GiB;
- 1 Elastic IP.

Después:
1. **Grupos de seguridad**, exactamente como la sección *1.1* de `MIGRAR_LABORATORIO.md`.
2. **RDS**, exactamente como la sección *1.2*. Puntos que más fallan en el laboratorio:
   - *Standard create*, no *Easy create*;
   - *Self managed* password;
   - **Enhanced Monitoring desactivado**;
   - sin Performance Insights;
   - *Don't connect to an EC2 compute resource*;
   - *Initial database name* = `vehiculo_iot`.

   Juan escribe la contraseña maestra y la guarda él.
3. **Si aparece «not authorized» o «You are not authorized…»**, lee el texto completo del error (qué acción y qué recurso) y aplica la tabla siguiente:

| El error menciona | Causa | Qué hacer |
|---|---|---|
| `iam:CreateRole`, `iam:PassRole` o *monitoring role* | Enhanced Monitoring crea un rol | Desactiva *Enhanced Monitoring* (sección *Monitoring*) y reintenta |
| `secretsmanager:` | Contraseña administrada por Secrets Manager | *Credentials management* → **Self managed** |
| `kms:` | Llave de cifrado propia | Deja la llave por defecto `aws/rds` (no elijas otra) |
| `rds:CreateDBInstance` con *explicit deny* | Tamaño u opción no permitida por el laboratorio | `db.t3.micro` (o `db.t4g.micro`), 20 GiB gp2/gp3 sin autoscaling, *Single-AZ*, plantilla *Free tier* o *Dev/Test*, sin Performance Insights ni RDS Proxy |
| `ec2:` o *subnet group* | Opción *Connect to an EC2 compute resource* o VPC nueva | *Don't connect*, VPC por defecto, *DB subnet group* por defecto |
| Región | El laboratorio solo permite ciertas regiones | Usa `us-east-1` |

   - Reintenta como máximo **3 veces**, cambiando solo lo que indica el error.
   - Si sigue bloqueado, **detente**, informa a Juan del mensaje exacto y ofrécele:
     - **(a)** esperar o preguntar al profesor (el laboratorio puede tener RDS bloqueado);
     - **(b)** el **Plan B**, si el curso lo permite.
   - **Mientras tanto**, puedes avanzar con la Fase 3 (EC2) y dejar la base para después.
4. Cuando el RDS esté *Available*, anota su **Endpoint** en el registro (no es secreto).

### Fase 3 · Servidor EC2

1. **Instancia, Elastic IP y escritorio remoto:** secciones *2.1*, *2.2* y *2.3* de `MIGRAR_LABORATORIO.md`.
   - Usa `vockey` (*AWS Details → Download PEM* en la página del laboratorio) o una llave nueva.
   - Para **Get password**, Juan sube el `.pem` y copia la contraseña de Administrator al cuadro de inicio de sesión del escritorio remoto. Tú no la repitas.
   - Anota la **Elastic IP** y el ID de la instancia.
2. **Dentro del EC2** instala Python y Git (sección *2.4*). Luego:
   ```powershell
   git clone https://github.com/JuanArmando30/Examen_IoT_T2.git C:\vehiculo_oit
   mkdir C:\vehiculo_oit\respaldos
   ```
3. **Copia de esta PC al EC2.** Explorador → Ctrl+C → ventana del escritorio remoto → Ctrl+V:
   - el `.env` del servidor viejo → `C:\vehiculo_oit\.env` (si se usará `-Nuevo`, no hay `.env` que copiar);
   - el `.sql` → `C:\vehiculo_oit\respaldos\`;
   - si no estaba en GitHub: `deploy\windows\configurar_env.ps1` → `C:\vehiculo_oit\deploy\windows\`.
4. **Conexión al RDS nuevo**, en PowerShell como Administrador. El script pide el endpoint, el usuario y la contraseña (Juan la escribe, oculta) y la clave de Gemini (opcional, también oculta):
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\configurar_env.ps1
   ```
5. **Instalar:**
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\instalar_servidor.ps1
   ```
   Debe terminar con `OK /health responde` y `/health/db: la base responde`.
6. **Datos y migraciones:** sección *2.7*. Primero `restaurar` (confirma escribiendo `vehiculo_iot`); debe decir `✓ Coincide con el respaldo.`. Después `migrar estado`.
   - Si hay **pendientes**:
     1. `migrar probar`;
     2. con el visto bueno de Juan, `migrar aplicar --respaldo respaldos\<archivo>.sql`.
   - Al final, `actualizar_servidor.ps1`.
7. Dentro del EC2, `Invoke-RestMethod http://127.0.0.1:8000/health/db` debe dar `estado = ok`.

### Fase 4 · Dominio (con confirmación)

1. Explica a Juan que el dominio dejará de apuntar al servidor viejo y pide confirmación.
2. Juan inicia sesión en <https://www.duckdns.org>. En **vehiculos-juan**, escribe la **Elastic IP** nueva y pulsa **update ip**.
3. **Desde esta PC** (espera 1 a 5 minutos y repite si el DNS aún no cambia):
   ```powershell
   cd "C:\Users\Juana\OneDrive\Documentos\9no Semestre\Implementación De Soluciones IoT\Proyecto Excavadora IoT\backend"
   powershell -ExecutionPolicy Bypass -File deploy\verificar_migracion.ps1 -IpEsperada <ELASTIC_IP>
   ```
   Debe terminar en **«Todo bien: el servidor nuevo está listo.»**
   - Si falla el certificado, en el EC2 revisa `C:\caddy\caddy.log` y reinicia Caddy: `Stop-ScheduledTask VehiculoCaddy; Start-ScheduledTask VehiculoCaddy`.

### Fase 5 · Comprobar el proyecto completo (con Juan)

1. **Página:** abre la página con **Ctrl+F5**. Juan inicia sesión con su cuenta de administrador. Revisa:
   - Control: los indicadores **WSS, AWS y RDS en verde**;
   - Monitoreo, Administración (Inventario, Bitácora) y el modo invitado.
2. **Voz con IA** (si se puso la clave): modo Voz → escribe *«excavadora, haz lo contrario de reversa»* → debe aparecer «🤖 …» y AVANZAR. Si dice *«uso el intérprete local»*, revisa en el EC2 `C:\vehiculo_oit\api.log` buscando `Gemini`.
3. **ESP32:** Juan la desconecta y la vuelve a conectar. En el monitor serie debe aparecer `[WSS] CONECTADO al canal del vehiculo.`. No se toca `secretos.h`, salvo en la contingencia sin `.env`.
4. Diagnóstico opcional en el EC2: `powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\diagnostico_servidor.ps1`.

### Fase 6 · Cierre

- Resume a Juan:
  - qué quedó;
  - la Elastic IP y el endpoint (no secretos);
  - cualquier aviso, por ejemplo los datos posteriores al 3-dic que se perdieron.
- **Laboratorio viejo:** pregunta antes de detener o borrar algo. Si ya venció, no hay nada que hacer.
- **Recomendaciones a Juan:**
  - detener el EC2 y el RDS cuando no use el proyecto (el RDS detenido se enciende solo a los 7 días);
  - sacar de vez en cuando un respaldo (`python -m app.db.respaldo crear`) y bajarlo a la carpeta `respaldos` de su PC.

## 4. Contingencia: sin `.env` viejo

Solo con el visto bueno de Juan. En el EC2, **en lugar** del paso 4 de la Fase 3:
```powershell
powershell -ExecutionPolicy Bypass -File C:\vehiculo_oit\deploy\windows\configurar_env.ps1 -Nuevo
```
Genera ahí mismo un `TOKEN_SECRETO` y claves nuevas (no se muestran). Consecuencias:
- se cierran todas las sesiones (los usuarios vuelven a entrar con su contraseña de siempre);
- **la credencial de la ESP32 deja de valer.** Después de la Fase 4:
  1. en la página → **Administración → Inventario**, botón **Dispositivo** de la unidad → **Generar otra** (o **Generar credencial**). Se muestra una sola vez: Juan la copia, tú no la repites;
  2. Juan la pega en `TOKEN_DISPOSITIVO` de `secretos.h` y vuelve a cargar la ESP32. `secretos.h` **nunca** va a git;
- los códigos de restablecimiento de contraseña pendientes dejan de valer.

## 5. Plan B: MySQL dentro del EC2 (solo si RDS sigue bloqueado y Juan lo aprueba)

Cambia la arquitectura (el curso puede exigir RDS), por eso **solo con aprobación**.
1. EC2 de al menos `t3.medium`.
2. Instala *MySQL Community Server 8.4* (instalador MSI de <https://dev.mysql.com/downloads/installer/>), *Server only*, puerto 3306, servicio de Windows al arrancar. Juan escribe la contraseña de `root`.
3. En PowerShell del EC2 (cambia la ruta si la versión es otra):
   ```powershell
   & "C:\Program Files\MySQL\MySQL Server 8.4\bin\mysql.exe" -u root -p -e "CREATE DATABASE vehiculo_iot CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;"
   ```
4. En `configurar_env.ps1`:
   - endpoint `127.0.0.1`, usuario `root` y su contraseña;
   - `instalar_servidor.ps1` avisará que `DB_HOST` no es RDS, y es lo esperado.
5. **No** abras el 3306 en el grupo de seguridad ni en el firewall.
6. Restaurar y seguir igual desde la Fase 3, paso 5.
7. Si después se desbloquea RDS, se migra con `respaldo crear` → `restaurar` en el RDS → `configurar_env.ps1` → `actualizar_servidor.ps1`.

## 6. Problemas frecuentes

Además de la tabla de `MIGRAR_LABORATORIO.md`:

| Síntoma | Qué hacer |
|---|---|
| El escritorio remoto no conecta | La regla RDP (3389) de `sg-web-vehiculos` es *My IP*: si cambió la IP de la casa, edítala. Espera ~4 min tras crear la instancia |
| No se puede pegar archivos en el escritorio remoto | En `mstsc` → *Mostrar opciones* → *Recursos locales* → marca *Portapapeles*; o en *Más…* comparte la unidad C: y copia desde `\\tsclient\C\...` |
| `configurar_env.ps1` dice *no se puede ejecutar scripts* | Usa exactamente `powershell -ExecutionPolicy Bypass -File ...` |
| `verificar_migracion.ps1`: DNS apunta a la IP vieja | DuckDNS no se actualizó o falta esperar; repite en 2 minutos |
| `verificar_migracion.ps1`: CORS falla | `CORS_ORIGINS` del `.env` debe ser `https://juanarmando30.github.io`; tras corregir, `actualizar_servidor.ps1` |
| La página muestra RDS en rojo | En el EC2: `Invoke-RestMethod http://127.0.0.1:8000/health/db` y revisa la regla 3306 de `sg-rds-vehiculos` (origen = `sg-web-vehiculos`) |
