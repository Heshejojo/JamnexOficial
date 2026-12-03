-- Consultas de solo lectura para revisar el mapeo antes de importar.

-- Divisiones: jmn_base.subprocesos hacia public.procesos.
SELECT
    s.sp_id AS jmn_division_id,
    trim(s.sp_nombre) AS jmn_division,
    p.id AS public_proceso_id,
    p.nombre AS public_proceso,
    CASE
        WHEN p.id IS NULL THEN 'FALTA EN public.procesos'
        ELSE 'YA EXISTE'
    END AS estado
FROM jmn_base.subprocesos s
LEFT JOIN public.procesos p
    ON upper(regexp_replace(trim(p.nombre), '[[:space:]]+', ' ', 'g'))
     = upper(regexp_replace(trim(s.sp_nombre), '[[:space:]]+', ' ', 'g'))
WHERE s.sp_simoce = 1
ORDER BY s.sp_id;

-- Zonas: jmn_base.areas marcadas como zona hacia public.subprocesos.
SELECT
    a.area_id AS jmn_zona_id,
    trim(a.area_nombre) AS jmn_zona,
    trim(s.sp_nombre) AS jmn_division,
    p.id AS public_proceso_id,
    z.id AS public_subproceso_id,
    z.nombre AS public_zona,
    CASE
        WHEN p.id IS NULL THEN 'FALTA DIVISION EN public.procesos'
        WHEN z.id IS NULL THEN 'FALTA ZONA EN public.subprocesos'
        ELSE 'YA EXISTE'
    END AS estado
FROM jmn_base.areas a
JOIN jmn_base.subprocesos s
    ON s.sp_id = a.sp_id
   AND s.sp_simoce = 1
LEFT JOIN public.procesos p
    ON upper(regexp_replace(trim(p.nombre), '[[:space:]]+', ' ', 'g'))
     = upper(regexp_replace(trim(s.sp_nombre), '[[:space:]]+', ' ', 'g'))
LEFT JOIN public.subprocesos z
    ON z.proceso_id = p.id
   AND upper(regexp_replace(trim(z.nombre), '[[:space:]]+', ' ', 'g'))
     = upper(regexp_replace(
           trim(regexp_replace(a.area_nombre, '^ZONA[[:space:]]+', '', 'i')),
           '[[:space:]]+',
           ' ',
           'g'
       ))
WHERE a.sp_es_zona = 1
ORDER BY s.sp_id, a.area_id;

-- Filas del origen que no se trataran como zonas.
SELECT sp_es_zona, count(*) AS registros
FROM jmn_base.areas
WHERE sp_es_zona <> 1
GROUP BY sp_es_zona
ORDER BY sp_es_zona;

-- Departamentos actuales de public: solo consulta, no se modifican.
SELECT
    a.id AS public_area_id,
    p.nombre AS division,
    s.nombre AS zona,
    a.nombre AS departamento
FROM public.areas a
LEFT JOIN public.subprocesos s ON s.id = a.subproceso_id
LEFT JOIN public.procesos p ON p.id = s.proceso_id
ORDER BY p.nombre, s.nombre, a.nombre;

-- Clasificaciones que el importador agrega como departamentos sin zona.
SELECT
    pz.pz_id,
    trim(pz.pz_nombre) AS departamento_origen,
    a.id AS public_area_id,
    a.nombre AS public_departamento,
    CASE
        WHEN a.id IS NULL THEN 'FALTA EN public.areas'
        ELSE 'YA EXISTE'
    END AS estado
FROM jmn_base.procesos_zona pz
LEFT JOIN public.areas a
    ON a.subproceso_id IS NULL
   AND upper(regexp_replace(trim(a.nombre), '[[:space:]]+', ' ', 'g'))
     = upper(regexp_replace(trim(pz.pz_nombre), '[[:space:]]+', ' ', 'g'))
WHERE upper(regexp_replace(trim(pz.pz_nombre), '[[:space:]]+', ' ', 'g'))
    IN ('CCC', 'COMERCIAL', 'MEDICION')
ORDER BY pz.pz_id;

-- Asociaciones de clasificación de origen: se consultan aparte y no se importan como zonas.
SELECT
    pz.pz_id,
    pz.pz_nombre,
    apz.area_id AS jmn_area_id,
    a.area_nombre AS jmn_area
FROM jmn_base.procesos_zona pz
LEFT JOIN jmn_base.areas_procesos_zona apz ON apz.pz_id = pz.pz_id
LEFT JOIN jmn_base.areas a ON a.area_id = apz.area_id
ORDER BY pz.pz_id, apz.area_id;
