import fs from 'fs'; import pg from 'pg';
const url=fs.readFileSync('C:/Users/ISO/.sb_db.url','utf8').trim();
const c=new pg.Client({connectionString:url,ssl:{rejectUnauthorized:false}});await c.connect();
// candidatos: lineas de guia INGRESO CERRADA donde la linea esta SUB-registrada (aplicada > cierre+edits)
const CAND=`
with lin as (
  select g.id_guia, d.linea, d.cod_producto, d.id_detalle, d.cantidad_aplicada aplicada,
    'MOVID_'||g.id_guia||'#'||d.linea cierre_id,
    coalesce((select m.delta from wh.stock_movimientos m where m.id_mov='MOVID_'||g.id_guia||'#'||d.linea),0) cierre_delta,
    coalesce((select sum(m.delta) from wh.stock_movimientos m where m.origen=d.id_detalle),0) edits
  from wh.guias g join wh.guia_detalle d on d.id_guia=g.id_guia
  where g.estado='CERRADA' and g.tipo like 'INGRESO%' and g.tipo<>'INGRESO_ENVASADO'
)
select * from lin where round(aplicada - (cierre_delta+edits),3) > 0`;
try{
  const cand=(await c.query(CAND)).rows;
  const prods=[...new Set(cand.map(r=>r.cod_producto))];
  console.log('lineas candidatas (sub-registradas):',cand.length,'| productos:',prods.length);
  let okP=0, noP=0, rowsChange=0; const okList=[];
  for(const cod of prods){
    await c.query('BEGIN');
    try{
      const real=(await c.query(`select cantidad_disponible v from wh.stock where cod_producto=$1`,[cod])).rows[0]?.v;
      if(real==null){ await c.query('ROLLBACK'); noP++; continue; }
      // corregir cada cierre candidato de este producto: delta = aplicada - edits
      for(const r of cand.filter(x=>x.cod_producto===cod)){
        await c.query(`update wh.stock_movimientos set delta=$1 where id_mov=$2`,[Number(r.aplicada)-Number(r.edits), r.cierre_id]);
      }
      await c.query(`with ord as (select id_mov, sum(delta) over (order by fecha,id_mov) run, sum(delta) over (order by fecha,id_mov)-delta ra from wh.stock_movimientos where cod_producto=$1) update wh.stock_movimientos m set stock_antes=o.ra,stock_despues=o.run from ord o where m.id_mov=o.id_mov and m.cod_producto=$1`,[cod]);
      const v=(await c.query(`select coalesce(sum(delta),0) s from wh.stock_movimientos where cod_producto=$1`,[cod])).rows[0].s;
      if(Math.abs(Number(v)-Number(real))<0.01){ okP++; rowsChange+=cand.filter(x=>x.cod_producto===cod).length; okList.push(cod); }
      else noP++;
    }catch(e){ noP++; }
    await c.query('ROLLBACK'); // DRY RUN
  }
  console.log('PRODUCTOS que CUADRAN (aplicables):',okP,'| que NO cuadran (se dejan):',noP);
  console.log('lineas de ingreso a corregir en los que cuadran:',rowsChange);
  console.log('muestra productos aplicables:',okList.slice(0,12).join(', '));
}catch(e){console.error('ERR:',e.message);}
await c.end();
