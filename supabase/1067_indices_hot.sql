-- 1067 · perf · índices: quitar 3 que no se leen (2 de ellos bloquean las actualizaciones HOT del heartbeat)
--        y crear wh.envasados(fecha) — MOS/ME/WH (rzbzdeipbtqkzjqdchqk)
-- ⚠ SE APLICA FUERA DE TRANSACCIÓN: DROP/CREATE INDEX CONCURRENTLY no puede ir dentro de begin/commit.
--   NO usar apply.cjs (envuelve en begin/commit). Ejecutar cada sentencia suelta, una por una, p.ej.:
--     node C:/Users/ISO/.sb/q.cjs "<sentencia>"
--   (q.cjs no abre transacción; tablas chicas: 592, 6 y 1.395 filas -> cada sentencia tarda < 1 s.)
--   CONCURRENTLY espera a que terminen las transacciones que ya tocan la tabla, pero no bloquea lecturas ni escrituras.
-- Rollback: 1067_rollback.sql (recrea las definiciones vivas exactas de pg_indexes.indexdef y quita el índice nuevo).
-- Ventana de estadísticas usada: desde el reinicio del 2026-12-01 07:34 Lima (un día de venta completo).
--
-- Usuarios verificados (pg_proc completo + Edges mint-* + front) y EXPLAIN dentro de tx con DROP INDEX + ROLLBACK:
--
-- 1) mos.ix_dispositivos_revocados (estado, ultima_conexion) WHERE estado IN ('INACTIVO','SUSPENDIDO','CANCELADO_AUTO')
--    · Es el ÚNICO índice que contiene ultima_conexion. Postgres decide HOT por columnas (clave + predicado de los
--      parciales), no por si la fila cumple el predicado: TODO update de ultima_conexion (heartbeats de
--      estado_bloqueo_usuario, heartbeat_personal, registrar_ingreso_personal, también de equipos ACTIVO) deja de ser
--      HOT y escribe en los 4 índices de la tabla. Hoy solo 101 de 8.321 updates fueron HOT.
--    · Único lector: mos.get_flags (CTE rev: estado in ('INACTIVO','SUSPENDIDO') and ultima_conexion > now()-30d
--      order by ultima_conexion desc limit 500). 893 lecturas.
--      Con el índice: Index Scan ix_dispositivos_revocados, 10 buffers, 0,088 ms.
--      Sin el índice: Index Scan ix_dispositivos_estado (ya existe, sobre estado) + filtro, 12 buffers, 0,068 ms.
--      => no se degrada; NO hace falta el parcial (estado) where ...: ix_dispositivos_estado ya cubre ese acceso.
--    · El resto de consultas sobre estado usan upper(coalesce(estado,'')) (no indexables) o estado = 'ACTIVO' /
--      'PENDIENTE_APROBACION' (ix_dispositivos_estado). Las Edges mint-* filtran por id_dispositivo (pkey).
drop index concurrently if exists mos.ix_dispositivos_revocados;

-- 2) mos.ix_dispositivos_app (app): 0 lecturas en el día. Ninguna consulta filtra app sola de forma indexable
--    (purgante_estado: app in (...) and estado='ACTIVO' -> usa ix_dispositivos_estado, 11 buffers, igual sin él;
--    catv_*: lower(coalesce(app,'')) no indexable). Se quita: menos mantenimiento en cada alta/edición de equipo.
drop index concurrently if exists mos.ix_dispositivos_app;

-- 3) me.idx_me_presencia_zona_seen (zona, last_seen desc): 0 lecturas; la tabla tiene 6 filas en 1 página (la purga
--    borra a los 10 min), así que todo lector hace Seq Scan de 1 buffer con o sin índice (presencia_por_zona,
--    enviar_mensaje, cron_considerados_avisar con upper(btrim(zona)), personal_dia_zona con upper(coalesce(zona,''))).
--    Contiene last_seen, que cambia en CADA pulso: hoy 0 de 5.281 updates fueron HOT. Sin él, el pulso puede ser HOT.
drop index concurrently if exists me.idx_me_presencia_zona_seen;

-- 4) wh.envasados(fecha): 1.395 filas / 36 páginas, 7.407 Seq Scan en el día. Medido en tx con CREATE INDEX + ROLLBACK
--    (segunda llamada de cada caso, sin el costo de la primera planificación):
--      recomputar_dia (3 consultas de envasado por persona, ya sargables por 1062): 36 -> 3-4 buffers cada una (Index Scan).
--      resumen_dia (sargable por 1065, ya vivo): -32 buffers por llamada (544 -> 512; 2.784 -> 2.751), -2 a -3 ms.
--      personal_dia_zona ALMACEN: con 1068 -32/-33 buffers por llamada (343 -> 311; 210 -> 177); sin 1068 no lo usa.
--      liquidaciones_pendientes: SOLO lo usa si su lateral de colaboraciones se vuelve sargable (no está en 1068):
--        5.955 -> 904 buffers y 78 -> 14 ms (default 30 días); 12.529 -> 1.788 y 166 -> 26 ms (60 días). Ver informe.
--    Costo: índice de ~40 kB; wh.envasados recibe pocas inserciones al día (wh.registrar_envasado).
create index concurrently if not exists ix_wh_envasados_fecha on wh.envasados (fecha);

-- Verificación (correr después):
--   a) el índice nuevo quedó VÁLIDO (un CONCURRENTLY cortado deja un índice INVALID y "if not exists" lo saltaría):
-- select indexrelid::regclass as indice, indisvalid as valido, indisready as listo
--   from pg_index where indexrelid = 'wh.ix_wh_envasados_fecha'::regclass;
--      Si valido = false: drop index concurrently if exists wh.ix_wh_envasados_fecha; y volver a crearlo.
--   b) los 3 borrados ya no existen (debe devolver 0 filas; un DROP CONCURRENTLY cortado deja el índice INVALID: repetirlo):
-- select schemaname, indexname from pg_indexes
--  where indexname in ('ix_dispositivos_revocados','ix_dispositivos_app','idx_me_presencia_zona_seen');
--   c) a las 24 h: HOT de los pulsos (n_tup_hot_upd / n_tup_upd debería subir mucho desde 1% y 0%):
-- select schemaname, relname, n_tup_upd, n_tup_hot_upd from pg_stat_user_tables
--  where (schemaname, relname) in (('mos','dispositivos'), ('me','presencia'));
