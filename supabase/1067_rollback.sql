-- 1067 ROLLBACK · recrea los 3 índices borrados con su definición viva exacta (pg_indexes.indexdef al 2026-12-01)
-- y quita el índice nuevo de wh.envasados.
-- ⚠ FUERA DE TRANSACCIÓN (CONCURRENTLY): una sentencia por llamada, p.ej.
--     node C:/Users/ISO/.sb/q.cjs "<sentencia>"
-- Definiciones vivas tomadas de pg_indexes (sin CONCURRENTLY / IF NOT EXISTS, que se agregan aquí):
--   CREATE INDEX ix_dispositivos_revocados ON mos.dispositivos USING btree (estado, ultima_conexion) WHERE (estado = ANY (ARRAY['INACTIVO'::text, 'SUSPENDIDO'::text, 'CANCELADO_AUTO'::text]))
--   CREATE INDEX ix_dispositivos_app ON mos.dispositivos USING btree (app)
--   CREATE INDEX idx_me_presencia_zona_seen ON me.presencia USING btree (zona, last_seen DESC)
create index concurrently if not exists ix_dispositivos_revocados on mos.dispositivos using btree (estado, ultima_conexion) where (estado = any (array['INACTIVO'::text, 'SUSPENDIDO'::text, 'CANCELADO_AUTO'::text]));
create index concurrently if not exists ix_dispositivos_app on mos.dispositivos using btree (app);
create index concurrently if not exists idx_me_presencia_zona_seen on me.presencia using btree (zona, last_seen desc);
drop index concurrently if exists wh.ix_wh_envasados_fecha;

-- Verificación: las 3 filas con valido = true y wh.ix_wh_envasados_fecha ausente.
-- select indexrelid::regclass as indice, indisvalid as valido from pg_index
--  where indexrelid::regclass::text in ('mos.ix_dispositivos_revocados','mos.ix_dispositivos_app','me.idx_me_presencia_zona_seen','wh.ix_wh_envasados_fecha');
-- Comparar con la definición original: debe coincidir con las 3 líneas de arriba.
-- select indexdef from pg_indexes where indexname in ('ix_dispositivos_revocados','ix_dispositivos_app','idx_me_presencia_zona_seen');
