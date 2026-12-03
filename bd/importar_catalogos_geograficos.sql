BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM jmn_base.subprocesos
        WHERE sp_simoce = 1
    ) THEN
        RAISE EXCEPTION 'No hay divisiones de SIMOCE en jmn_base.subprocesos';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM jmn_base.areas
        WHERE sp_es_zona = 1
    ) THEN
        RAISE EXCEPTION 'No hay zonas en jmn_base.areas';
    END IF;
END;
$$;

-- Agrega divisiones faltantes; conserva las existentes.
INSERT INTO public.procesos (nombre, descripcion, activo)
SELECT trim(src.sp_nombre), '', true
FROM jmn_base.subprocesos src
WHERE src.sp_simoce = 1
  AND NULLIF(trim(src.sp_nombre), '') IS NOT NULL
  AND NOT EXISTS (
      SELECT 1
      FROM public.procesos dst
      WHERE upper(regexp_replace(trim(dst.nombre), '[[:space:]]+', ' ', 'g'))
          = upper(regexp_replace(trim(src.sp_nombre), '[[:space:]]+', ' ', 'g'))
  )
ON CONFLICT (nombre) DO NOTHING;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM jmn_base.subprocesos src
        WHERE src.sp_simoce = 1
          AND NOT EXISTS (
              SELECT 1
              FROM public.procesos dst
              WHERE upper(regexp_replace(trim(dst.nombre), '[[:space:]]+', ' ', 'g'))
                  = upper(regexp_replace(trim(src.sp_nombre), '[[:space:]]+', ' ', 'g'))
          )
    ) THEN
        RAISE EXCEPTION 'No se pudieron asociar todas las divisiones del origen';
    END IF;
END;
$$;

-- Agrega zonas faltantes y las asocia con su división; no modifica areas existentes.
WITH zonas_origen AS (
    SELECT DISTINCT ON (
        src_area.sp_id,
        upper(regexp_replace(
            trim(regexp_replace(src_area.area_nombre, '^ZONA[[:space:]]+', '', 'i')),
            '[[:space:]]+',
            ' ',
            'g'
        ))
    )
        src_area.sp_id,
        trim(regexp_replace(src_area.area_nombre, '^ZONA[[:space:]]+', '', 'i')) AS nombre,
        upper(regexp_replace(
            trim(regexp_replace(src_area.area_nombre, '^ZONA[[:space:]]+', '', 'i')),
            '[[:space:]]+',
            ' ',
            'g'
        )) AS nombre_normalizado
    FROM jmn_base.areas src_area
    WHERE src_area.sp_es_zona = 1
    ORDER BY
        src_area.sp_id,
        upper(regexp_replace(
            trim(regexp_replace(src_area.area_nombre, '^ZONA[[:space:]]+', '', 'i')),
            '[[:space:]]+',
            ' ',
            'g'
        )),
        src_area.area_id
),
zonas_mapeadas AS (
    SELECT dst_proceso.id AS proceso_id, src_zona.nombre
    FROM zonas_origen src_zona
    JOIN jmn_base.subprocesos src_division
      ON src_division.sp_id = src_zona.sp_id
     AND src_division.sp_simoce = 1
    JOIN public.procesos dst_proceso
      ON upper(regexp_replace(trim(dst_proceso.nombre), '[[:space:]]+', ' ', 'g'))
       = upper(regexp_replace(trim(src_division.sp_nombre), '[[:space:]]+', ' ', 'g'))
)
INSERT INTO public.subprocesos (proceso_id, nombre, descripcion, activo)
SELECT src.proceso_id, src.nombre, '', true
FROM zonas_mapeadas src
WHERE NULLIF(src.nombre, '') IS NOT NULL
  AND NOT EXISTS (
      SELECT 1
      FROM public.subprocesos dst
      WHERE dst.proceso_id = src.proceso_id
        AND upper(regexp_replace(trim(dst.nombre), '[[:space:]]+', ' ', 'g'))
          = upper(regexp_replace(trim(src.nombre), '[[:space:]]+', ' ', 'g'))
  )
ON CONFLICT (proceso_id, nombre) DO NOTHING;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM jmn_base.areas src_area
        JOIN jmn_base.subprocesos src_division
          ON src_division.sp_id = src_area.sp_id
         AND src_division.sp_simoce = 1
        JOIN public.procesos dst_proceso
          ON upper(regexp_replace(trim(dst_proceso.nombre), '[[:space:]]+', ' ', 'g'))
           = upper(regexp_replace(trim(src_division.sp_nombre), '[[:space:]]+', ' ', 'g'))
        WHERE src_area.sp_es_zona = 1
          AND NOT EXISTS (
              SELECT 1
              FROM public.subprocesos dst_zona
              WHERE dst_zona.proceso_id = dst_proceso.id
                AND upper(regexp_replace(trim(dst_zona.nombre), '[[:space:]]+', ' ', 'g'))
                  = upper(regexp_replace(
                      trim(regexp_replace(src_area.area_nombre, '^ZONA[[:space:]]+', '', 'i')),
                      '[[:space:]]+',
                      ' ',
                      'g'
                  ))
          )
    ) THEN
        RAISE EXCEPTION 'No se pudieron asociar todas las zonas del origen';
    END IF;
END;
$$;

-- Conserva las clasificaciones operativas como departamentos independientes.
DO $$
BEGIN
    IF EXISTS (
        SELECT expected.nombre
        FROM (VALUES ('CCC'), ('COMERCIAL'), ('MEDICION')) AS expected(nombre)
        WHERE NOT EXISTS (
            SELECT 1
            FROM jmn_base.procesos_zona src
            WHERE upper(regexp_replace(trim(src.pz_nombre), '[[:space:]]+', ' ', 'g'))
                = expected.nombre
        )
    ) THEN
        RAISE EXCEPTION 'Falta CCC, COMERCIAL o MEDICION en jmn_base.procesos_zona';
    END IF;
END;
$$;

INSERT INTO public.areas (nombre, descripcion, activo, subproceso_id)
SELECT DISTINCT ON (src.nombre_normalizado)
    src.nombre,
    '',
    true,
    NULL
FROM (
    SELECT
        trim(pz_nombre) AS nombre,
        upper(regexp_replace(trim(pz_nombre), '[[:space:]]+', ' ', 'g')) AS nombre_normalizado
    FROM jmn_base.procesos_zona
    WHERE upper(regexp_replace(trim(pz_nombre), '[[:space:]]+', ' ', 'g'))
        IN ('CCC', 'COMERCIAL', 'MEDICION')
) src
WHERE NOT EXISTS (
    SELECT 1
    FROM public.areas dst
    WHERE dst.subproceso_id IS NULL
      AND upper(regexp_replace(trim(dst.nombre), '[[:space:]]+', ' ', 'g'))
        = src.nombre_normalizado
)
ORDER BY src.nombre_normalizado, src.nombre
ON CONFLICT DO NOTHING;

COMMIT;
