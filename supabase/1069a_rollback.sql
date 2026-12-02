-- 1069a ROLLBACK · quita SOLO los 3 índices de expresión creados por 1069a (no toca ningún índice previo).
-- ⚠ FUERA DE TRANSACCIÓN (DROP INDEX CONCURRENTLY): una sentencia por llamada, p.ej.
--     node C:/Users/ISO/.sb/q.cjs "<sentencia>"
-- Si 1069b ya está aplicado, sigue siendo correcto sin estos índices (vuelve a recorrer mos.productos por línea).
drop index concurrently if exists mos.ix_productos_sku_base_norm;
drop index concurrently if exists mos.ix_productos_cb_norm;
drop index concurrently if exists mos.ix_productos_id_norm;
-- Las estadísticas de expresión se borran solas con el índice; no hace falta otro ANALYZE.
