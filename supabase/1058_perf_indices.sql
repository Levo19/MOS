-- 1058 · TANDA A (perf) · índices — MOS/ME (rzbzdeipbtqkzjqdchqk)
-- ⚠ SE APLICA FUERA DE TRANSACCIÓN: CREATE INDEX CONCURRENTLY no puede ir dentro de begin/commit.
--   NO usar apply.cjs (envuelve en begin/commit). Ejecutar cada sentencia suelta, una por una, p.ej.:
--     node C:/Users/ISO/.sb/q.cjs "<sentencia 1>"
--     node C:/Users/ISO/.sb/q.cjs "<sentencia 2>"
--   (q.cjs no abre transacción; su statement_timeout de 20 s sobra: medido en ensayo, ambos índices
--    juntos se construyen en ~0,25 s.)
-- Tras aplicar, verificar que quedaron VÁLIDOS (un CONCURRENTLY cortado deja un índice INVALID, y
-- "if not exists" lo saltaría en un reintento): ver consulta de verificación al final.
-- No se borra ningún índice.

-- 1) Sondeo de voz de Yapes (me.yape_pendientes_anuncio -> mos.yape_pendientes_anuncio, ~15,9k llamadas en
--    14 h): "where not anunciado and ts_notificacion > now() - 30 min order by ts_notificacion limit 20"
--    hoy es Seq Scan de mos.yapes_entrantes (354 buffers por llamada). Con el índice parcial: 1-7 buffers.
create index concurrently if not exists ix_yapes_no_anunciado
  on mos.yapes_entrantes (ts_notificacion)
  where not anunciado;

-- 2) Auditorías del día (me.datos_turno, mos.resumen_todos_dia, mos.recomputar_dia vía 1057/futuro):
--    me.auditorias no tenía índice por fecha (Seq Scan 197 buffers, 6,7k seq scans desde el reinicio).
--    Con el rango sargable de 1057: Index Only Scan de 2 buffers.
create index concurrently if not exists ix_me_auditorias_fecha
  on me.auditorias (fecha);

-- Verificación (correr después; ambas filas deben salir valido = true):
-- select indexrelid::regclass as indice, indisvalid as valido, indisready as listo
--   from pg_index where indexrelid in ('mos.ix_yapes_no_anunciado'::regclass, 'me.ix_me_auditorias_fecha'::regclass);
-- Si alguno sale valido = false: drop index concurrently <nombre>; y volver a crearlo.
