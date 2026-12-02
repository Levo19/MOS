-- 1059 ROLLBACK · restaura me.zona_stock(jsonb) a su version viva previa (pg_get_functiondef, 2026-12-01).
-- md5 de la definicion previa: 84a462d6489dea4c0c2048123bbbf6d4
-- Seguro en cualquier orden: el cliente ME sin eco 'zona' usa la respuesta como tabla completa (comportamiento previo).
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '3s';
set local statement_timeout = '15s';

CREATE OR REPLACE FUNCTION me.zona_stock(p jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
        where coalesce(sz.cantidad, 0) <> 0
      ),
      '[]'::jsonb
    )
  );
$function$;

revoke all on function me.zona_stock(jsonb) from public;
grant execute on function me.zona_stock(jsonb) to service_role, authenticated;

select 'me.zona_stock' as fn, md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) as md5,
       md5(pg_get_functiondef('me.zona_stock(jsonb)'::regprocedure)) = '84a462d6489dea4c0c2048123bbbf6d4' as igual_a_previa;
