-- 1066 ROLLBACK · quita la telemetría de almacenamiento (objetos 100% nuevos: no hay versión previa que restaurar).
-- Los clientes (ME/WH/MOS) toleran que la RPC no exista: StorageTele traga el error y no reintenta en bucle.
-- Aplicar con: node C:/Users/ISO/.sb/apply.cjs <este archivo>
set local lock_timeout = '5s';

select cron.unschedule(jobid) from cron.job where jobname = 'mos-storage-purga';
drop function if exists mos.cron_storage_purga();
drop function if exists mos.storage_equipos(jsonb);
drop function if exists mos.reportar_storage(jsonb);
drop table if exists mos.dispositivo_storage_hist;
drop table if exists mos.dispositivo_storage;
