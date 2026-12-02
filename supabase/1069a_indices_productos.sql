-- 1069a · perf · 3 índices de expresión en mos.productos — MOS (rzbzdeipbtqkzjqdchqk)
-- ⚠ SE APLICA FUERA DE TRANSACCIÓN: CREATE INDEX CONCURRENTLY no puede ir dentro de begin/commit.
--   NO usar apply.cjs. Ejecutar cada sentencia suelta, una por una:
--     node C:/Users/ISO/.sb/q.cjs "<sentencia>"
--   (2.268 filas / 933 páginas: cada índice se construyó en ~0,12 s en ensayo; ANALYZE ~0,2 s.)
-- Orden de aplicación de la tanda: 1067 -> 1069a -> 1068 -> 1069b. Rollback: 1069a_rollback.sql.
--
-- Por qué: mos.finanzas_dia_sku y mos._tk_linea_ok (finanzas_dia_sku_tickets) buscan el producto con
--   upper(btrim(coalesce(codigo_barra|id_producto|sku_base,''))) = ...  -> ningún índice sirve, y como cada fila de
--   mos.productos pesa ~1,7 kB (933 páginas), se recorre la tabla por CADA línea / ticket del día:
--     finanzas_dia_sku        0,64-1,1 M buffers, 2,9-4,9 s por llamada
--     finanzas_dia_sku_tickets 1,3-2,5 M buffers, 3,1-6,2 s por llamada
--   Con estos 3 índices (sin tocar las funciones, salida idéntica byte a byte en 13 casos): 9-14k y 41-47k buffers,
--   79-95 ms y 184-222 ms. Con 1069b además: 6-11k / 7-13k buffers, 12-22 ms / 36-63 ms.
--
-- HOT (verificado 01-dic): los índices de expresión solo leen sku_base, codigo_barra e id_producto, que YA están
--   indexadas (ix_productos_sku_base, ix_productos_codigo_barra, ix_productos_cb_recencia, productos_pkey): un update
--   que hoy es HOT lo seguirá siendo. Además mos.productos casi no se escribe: n_tup_upd = 0 desde el reinicio
--   (01-dic 07:34 Lima). Solo actualizar_producto (codigo_barra, sku_base) y lanzar_producto_nuevo (codigo_barra)
--   cambian esas columnas: son ediciones manuales de catálogo. Los triggers de la tabla (_touch_updated_at,
--   _tg_herencia_ficha, _tg_herencia_cascada, _tg_pres_granel_fijo, _bump_catalogo_version...) solo escriben
--   updated_at, descripcion_ia, categoria_ia, marca, sustitutos_*, id_categoria, ia_refresh, sust_stale y precio_fijo,
--   y _bump_catalogo_version escribe en mos.catalogo_meta. Ninguno toca columnas de estos índices.
-- Costo: ~3 x 100 kB y un poco más de trabajo en cada alta/edición de producto (poco frecuente).
create index concurrently if not exists ix_productos_sku_base_norm
  on mos.productos (upper(btrim(coalesce(sku_base, ''))));
create index concurrently if not exists ix_productos_cb_norm
  on mos.productos (upper(btrim(coalesce(codigo_barra, ''))));
create index concurrently if not exists ix_productos_id_norm
  on mos.productos (upper(btrim(coalesce(id_producto, ''))));
-- Estadísticas de las 3 expresiones (sin esto el planificador estima a ciegas hasta el próximo autoanalyze):
analyze mos.productos;

-- Verificación (correr después; las 3 filas deben salir valido = true):
-- select indexrelid::regclass as indice, indisvalid as valido, indisready as listo
--   from pg_index where indexrelid::regclass::text in
--   ('mos.ix_productos_sku_base_norm','mos.ix_productos_cb_norm','mos.ix_productos_id_norm');
-- Si alguno sale valido = false: drop index concurrently if exists <nombre>; y volver a crearlo.
-- Estadísticas cargadas (3 filas):
-- select indexrelid::regclass, count(*) from pg_statistic s join pg_index i on i.indexrelid = s.starelid
--  where i.indrelid = 'mos.productos'::regclass and i.indexrelid::regclass::text like '%\_norm' group by 1;
