-- 1058 ROLLBACK · quita SOLO los 2 índices creados por 1058 (no toca ningún índice previo).
-- ⚠ FUERA DE TRANSACCIÓN (DROP INDEX CONCURRENTLY): una sentencia por llamada, p.ej.
--     node C:/Users/ISO/.sb/q.cjs "drop index concurrently if exists mos.ix_yapes_no_anunciado"
--     node C:/Users/ISO/.sb/q.cjs "drop index concurrently if exists me.ix_me_auditorias_fecha"
-- Las funciones de 1057 siguen siendo correctas sin estos índices (solo vuelven a Seq Scan en esas 2 tablas).
drop index concurrently if exists mos.ix_yapes_no_anunciado;
drop index concurrently if exists me.ix_me_auditorias_fecha;
