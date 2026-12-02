-- 1059 · me.zona_stock por zona (perf tanda B · ME 2.8.360 trae ME_ZONA_STOCK_POR_ZONA)
-- Hoy me.zona_stock devuelve TODA me.stock_zonas (todas las zonas) en cada bump de me.ops_meta['stock_zonas'],
-- en cada equipo ME. Con p.zona devuelve solo las filas de esa zona.
--
-- COMPATIBLE HACIA ATRAS (ensayado contra la viva en 1059_ensayo.mjs):
--   * sin p.zona (o vacia / sin alfanumericos / p null) => salida IDENTICA byte a byte a la viva: mismo shape
--     {ok, stock}, mismo orden (zona_id, cod_barras), mismo filtro cantidad <> 0, SIN la llave 'zona'.
--   * con p.zona => solo las filas cuya zona_id normalizada (upper, solo [A-Z0-9]) coincide con la pedida, y la
--     respuesta agrega el eco 'zona' (normalizado). El cliente ME solo trata la respuesta como "parcial" si trae
--     el eco; sin eco (servidor viejo) la usa como tabla completa, como siempre.
-- Misma firma, mismo lenguaje (sql), stable, security definer, search_path ''. create or replace conserva los
-- grants vivos (postgres, service_role, authenticated); se re-declaran igual por idempotencia.
-- Sin begin/commit propios: apply.cjs ya envuelve el archivo en una transaccion.
-- Base: pg_get_functiondef(me.zona_stock(jsonb)) viva al 2026-12-01.
set local lock_timeout = '3s';
set local statement_timeout = '15s';

CREATE OR REPLACE FUNCTION me.zona_stock(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with par as (
    select nullif(regexp_replace(upper(coalesce(p->>'zona', '')), '[^A-Z0-9]', '', 'g'), '') as zn
  )
  select jsonb_build_object(
    'ok', true,
    'stock', coalesce(
      (
        select jsonb_agg(
          jsonb_build_object(
            'Cod_Barras', sz.cod_barras,
            'Zona_ID',    sz.zona_id,
            'Cantidad',   sz.cantidad
          )
          order by sz.zona_id, sz.cod_barras
        )
        from me.stock_zonas sz
        cross join par
        where coalesce(sz.cantidad, 0) <> 0
          and (par.zn is null
               or regexp_replace(upper(coalesce(sz.zona_id, '')), '[^A-Z0-9]', '', 'g') = par.zn)
      ),
      '[]'::jsonb
    )
  ) || coalesce(
    (select jsonb_build_object('zona', par.zn) from par where par.zn is not null),
    '{}'::jsonb
  );
$function$;

revoke all on function me.zona_stock(jsonb) from public;
grant execute on function me.zona_stock(jsonb) to service_role, authenticated;

select 'me.zona_stock' as fn, md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) as md5;
