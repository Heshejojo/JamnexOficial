# Referencia de la API

La API se publica bajo `/api/`. Las rutas administrativas usan JWT; las rutas
que comienzan con `/device/` usan la credencial propia del dispositivo.

## Autenticación de usuarios

| Método | Ruta | Uso |
|---|---|---|
| POST | `/api/auth/login/` | Obtiene access y refresh JWT. |
| POST | `/api/auth/refresh/` | Renueva el access token. |
| POST | `/api/auth/logout/` | Cierra la sesión según la implementación vigente. |
| GET | `/api/usuarios/me/` | Consulta el usuario autenticado. |
| GET/POST | `/api/usuarios/` | Administra usuarios. |
| GET/POST | `/api/roles/` | Administra roles. |

Los permisos por módulo se asignan en `permisos`; la clave `zonas` controla
el acceso al módulo Ubicaciones y a `/api/areas/`. El rol `ADMIN` puede
modificar los módulos permitidos; `CONSULTA` puede consultar todos los módulos
(GET/HEAD/OPTIONS), pero no modificarlos.

Encabezado:

```http
Authorization: Bearer <access-token>
Content-Type: application/json
```

## Publicación y descarga de actualizaciones Android

Solo usuarios con rol `ADMIN` o superusuario pueden consultar y publicar
versiones. La carga usa `multipart/form-data`; el backend limita el APK a
100 MB, calcula SHA-256 y activa la versión más nueva.

| Método | Ruta | Autenticación | Uso |
|---|---|---|---|
| GET/POST | `/api/mobile/releases/` | JWT de administrador | Lista versiones y publica un APK con `version_code`, `version_name`, `apk` y `release_notes`. |
| GET | `/api/device/app-update/?current_version_code=16` | Token de dispositivo | Devuelve si hay una versión superior y sus metadatos de verificación. |
| GET | `/api/device/app-update/<id>/download/` | Token de dispositivo | Descarga la APK activa como archivo. |

El endpoint de consulta devuelve `download_endpoint` relativo a la base `/api`,
así que el cliente lo concatena con `API_BASE_URL`. El dispositivo verifica el
hash, el identificador de aplicación y el código de versión antes de abrir el
instalador del sistema; Android solicita confirmación al usuario.

## Rutas del dispositivo Android

Todas estas rutas usan:

```http
Authorization: Device <device-token>
Content-Type: application/json
```

### Registrar equipo

`POST /api/device/register/`

```json
{
  "device_uuid": "android-id",
  "fabricante": "Lenovo",
  "modelo": "LenovoTB-7104I",
  "version_android": "8.1.0",
  "android_sdk": 27,
  "ram_total": 2048,
  "almacenamiento_total": 16000
}
```

Devuelve la credencial del dispositivo. El agente la guarda localmente y la
reutiliza en las siguientes peticiones.

### Estado técnico

`POST /api/device/status/`

Recibe batería, RAM, almacenamiento, conexión, temperatura y timestamp. Crea
un registro de telemetría y actualiza `ultimo_contacto` del dispositivo.

### Tipo de red

`POST /api/device/network/`

```json
{ "tipo_conexion": "WIFI" }
```

Valores válidos: `WIFI`, `DATOS_MOVILES` y `SIN_CONEXION`.

### SIM detectada

`POST /api/device/sim/`

Recibe `sim_uuid`, ICCID, ranura, operador, país, número, eSIM, tecnología y
roaming. La vista identifica la SIM, actualiza su dispositivo y registra la
presencia histórica.

### Editar número de serie e ICCID desde Android

`POST /api/device/identity/`

Actualiza el número de serie del dispositivo autenticado y/o los ICCID de SIMs
que pertenecen a ese mismo dispositivo. Esta ruta es para correcciones hechas
en la APK; los reportes automáticos no reemplazan esos valores manuales.

```json
{
  "serial": "SERIAL-CORREGIDO",
  "sims": [
    {
      "sim_uuid": "subscription-id",
      "slot": 0,
      "iccid": "8952020320430379646"
    }
  ]
}
```

Se puede enviar solo `serial` o solo `sims`. Cada SIM debe identificarse por
`sim_uuid` o por `slot`. El servidor rechaza ICCIDs ya asignados a otra SIM y
no permite editar SIMs de otro dispositivo.

### Cantidad de SIMs

`POST /api/device/sims/status/`

```json
{ "sim_count": 2 }
```

Actualiza `sim_count_reported` y `sims_reported_at`. Un reporte de cero SIMs
solo se muestra como alerta después de 72 horas sin un reporte posterior.

### Consumo

`POST /api/device/consumption/`

```json
{
  "consumo_datos_movil": 0.08,
  "periodo": "diario",
  "sim_slot": 0
}
```

`periodo` puede ser `diario`, `semanal`, `mensual` o `personalizado`. Para el
periodo diario, el backend calcula el delta utilizando
`dispositivo + fecha + sim`. `sim_slot` permite asociar el reporte a la línea
de datos activa.

### Revocar credencial

`POST /api/dispositivos/<id>/revoke/`

Ruta administrativa para invalidar la credencial de un dispositivo.

## Catálogos y registros administrativos

| Recurso | Rutas |
|---|---|
| Divisiones | `GET/POST /api/procesos/`, `GET/PATCH/DELETE /api/procesos/<id>/` |
| Zonas | `GET/POST /api/subprocesos/`, `GET/PATCH/DELETE /api/subprocesos/<id>/` |
| Departamentos | `GET/POST /api/areas/`, `GET/PATCH/DELETE /api/areas/<id>/` |
| Terminales por departamento | `GET /api/zonas/dispositivos/`, `GET/PATCH /api/zonas/dispositivos/<id>/` |
| Trabajadores | `GET/POST /api/trabajadores/`, `GET/PUT/DELETE /api/trabajadores/<id>/` |
| Dispositivos | `GET/POST /api/dispositivos/`, `GET/PUT/PATCH/DELETE /api/dispositivos/<id>/` |
| SIMs | `GET/POST /api/sims/`, `GET/PUT/PATCH/DELETE /api/sims/<id>/` |
| Consumos | `GET /api/consumos/`, `GET /api/consumos/<id>/` |
| Redes | `GET /api/redes/`, `GET /api/redes/<id>/` |
| Batería | `GET/POST /api/bateria/`, `GET/PUT/DELETE /api/bateria/<id>/` |
| RAM | `GET/POST /api/ram/`, `GET/PUT/DELETE /api/ram/<id>/` |
| Almacenamiento | `GET/POST /api/almacenamiento/`, `GET/PUT/DELETE /api/almacenamiento/<id>/` |

Para crear una zona, envía `proceso_id` con el ID de la división; para crear un
departamento, envía `subproceso_id` con el ID de la zona. Para asignar o quitar
una terminal de un departamento, envía `PATCH` a
`/api/zonas/dispositivos/<id>/` con `{"area_id": <id>}` o `{"area_id": null}`.
La lectura del módulo Ubicaciones y las asignaciones requieren el permiso
`zonas`.
Los endpoints y campos conservan sus nombres actuales por compatibilidad.
En respuestas de dispositivos, `distribucion_nombre`, `division_nombre` y
`zona_nombre` representan respectivamente la división, la zona y el
departamento.
La eliminación de una división o zona se rechaza mientras tenga elementos
dependientes; un departamento no se elimina mientras tenga terminales,
trabajadores o relaciones asociadas.

## Operaciones de SIM

| Método | Ruta | Uso |
|---|---|---|
| POST | `/api/sims/<id>/status/` | Baja reversible o reactivación con `{ "activo": true/false }`. |
| GET | `/api/sims/<id>/historial/` | Historial de dispositivos y ranuras. |
| GET | `/api/sims/movimientos/` | Movimientos recientes. |
| GET | `/api/sims/conflicts/` | Conflictos de transferencia. |
| POST | `/api/sims/conflicts/<id>/<action>/` | `transfer`, `dismiss` o `acknowledge`. |
| GET/POST | `/api/asignaciones-sim/` | Asignaciones administrativas. |

## Dashboard y reportes

| Método | Ruta | Uso |
|---|---|---|
| GET | `/api/dashboard/summary/?anio=2026&mes=10` | Métricas y consumo del periodo. |
| GET | `/api/reportes/sims/<id>/exportar/?anio=2026&mes=10&formato=xlsx` | Excel mensual de una SIM. |
| GET | `/api/reportes/dispositivos/exportar/?anio=2026&mes=10&formato=xlsx` | Excel mensual de dispositivos. |

El Excel de SIM incluye resumen mensual, detalle diario y acumulado
progresivo. Un reporte anual se obtiene seleccionando cada mes del año; el
endpoint vigente es mensual.
