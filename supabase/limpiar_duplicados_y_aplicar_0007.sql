-- ============================================================
-- limpiar_duplicados_y_aplicar_0007.sql
--
-- PARA QUÉ
--   Por el bug de "al crear un turno se cargan 2 o 3 iguales" quedaron
--   turnos duplicados: el mismo paciente, con el mismo profesional, el
--   mismo día y en horarios que se pisan. Este script:
--     1) arma la lista de duplicados y muestra cuáles cancelaría;
--     2) los cancela (UPDATE estado = 'cancelado', nunca DELETE) y deja
--        en la bitácora un evento 'cancelado' con el detalle
--        'Duplicado (limpieza automática)';
--     3) aplica la restricción de la migración 0007
--        (turnos_paciente_sin_solape), que desde ahí impide en la base
--        que vuelva a pasar.
--
-- QUÉ TURNO SE CONSERVA DE CADA GRUPO
--   En este orden de preferencia:
--     - el que tiene la nota clínica (observación) cargada;
--     - el que ya está marcado realizado o ausente;
--     - el más antiguo (created_at).
--   Los demás que se pisen con uno conservado se cancelan. Se revisa toda
--   la tabla, no solo los últimos días: la 0007 no se puede aplicar si
--   queda un solo par de duplicados en cualquier fecha.
--
-- CÓMO CORRERLO
--   0. ANTES: backup (Supabase -> Database -> Backups).
--   1. MODO PRUEBA (no cambia nada): pegá el archivo entero en el SQL
--      Editor (Database -> SQL Editor -> New query) y ejecutalo tal cual.
--      El resultado lista, en la columna "que", lo que SE CANCELARÍA, y
--      en la primera fila si la 0007 ya está aplicada.
--   2. Revisá esa lista. Ojo sobre todo con:
--        - filas con tiene_observacion = true (se cancelaría un turno con
--          nota clínica: solo pasa si los dos duplicados tienen nota);
--        - turnos realizados/ausentes que se cancelan (afectan reportes);
--        - grupos que en realidad NO son duplicados (dos sesiones
--          distintas del mismo paciente que se pisan a propósito).
--      Si algo no cierra, cancelalo o corregilo a mano desde el panel y
--      volvé a correr el modo prueba.
--   3. APLICAR: cambiá 'no' por 'si' en la línea de set_config de abajo
--      y ejecutá de nuevo. Todo va en una única transacción: si algo
--      falla (por ejemplo la 0007 encuentra un solape que no se limpió),
--      no queda nada a medias.
--
-- SE PUEDE CORRER DOS VECES
--   La segunda vez no encuentra duplicados (ya están cancelados), no
--   escribe eventos nuevos, y la restricción ya existente se saltea.
--
-- No toca la reserva pública, ni las políticas, ni las funciones.
-- Los triggers de turnos dejan pasar este UPDATE: proteger_cambios_turno
-- (0014) solo frena al rol authenticated, y el de capacidad (0006) no
-- mira los turnos que pasan a cancelado.
-- ============================================================

-- 'no' = modo prueba (solo muestra) · 'si' = cancela y aplica la 0007
select set_config('limpieza.aplicar', 'no', false);

begin;

-- La 0001 ya la crea; por si la instalación es vieja.
create extension if not exists "btree_gist";

-- Lista de trabajo. Tabla temporal SIN "on commit drop" para poder
-- mostrarla después del commit (se borra sola al cerrar la sesión).
drop table if exists pg_temp._limpieza_duplicados;
create temp table _limpieza_duplicados (
  turno_id   uuid primary key,
  conserva   uuid not null,   -- el turno que se queda en su lugar
  cancelado  boolean not null default false
);

-- 1) Quiénes se cancelan. Recorre los turnos vigentes que tienen al menos
--    un "gemelo" (mismo profesional, paciente y fecha, horario solapado)
--    en orden de preferencia: el primero de cada grupo se conserva, y
--    cualquier otro que se pise con uno ya conservado va a la lista.
do $$
declare
  r       record;
  ganador uuid;
begin
  create temp table _conservados (
    id uuid, profesional_id uuid, paciente_id uuid, fecha date, rango rango_horario
  ) on commit drop;

  for r in
    select t.id, t.profesional_id, t.paciente_id, t.fecha,
           rango_horario(t.hora_inicio, t.hora_fin) as rango
    from turnos t
    where t.estado <> 'cancelado'
      and exists (
        select 1 from turnos o
        where o.id <> t.id
          and o.estado <> 'cancelado'
          and o.profesional_id = t.profesional_id
          and o.paciente_id = t.paciente_id
          and o.fecha = t.fecha
          and rango_horario(o.hora_inicio, o.hora_fin) && rango_horario(t.hora_inicio, t.hora_fin)
      )
    order by t.profesional_id, t.paciente_id, t.fecha,
             (exists (select 1 from observaciones ob where ob.turno_id = t.id)) desc,
             (t.estado in ('realizado', 'ausente')) desc,
             t.created_at, t.id
  loop
    select c.id into ganador
    from _conservados c
    where c.profesional_id = r.profesional_id
      and c.paciente_id = r.paciente_id
      and c.fecha = r.fecha
      and c.rango && r.rango
    limit 1;

    if ganador is null then
      insert into _conservados values (r.id, r.profesional_id, r.paciente_id, r.fecha, r.rango);
    else
      insert into _limpieza_duplicados (turno_id, conserva) values (r.id, ganador);
    end if;
  end loop;
end $$;

-- 2) y 3) Solo en modo 'si'.
do $$
begin
  if current_setting('limpieza.aplicar', true) is distinct from 'si' then
    raise notice 'Modo prueba: no se cambió nada.';
    return;
  end if;

  -- Cancelar (solo los que siguen vigentes) y dejar el evento en la
  -- bitácora de cada turno efectivamente cancelado en esta corrida.
  with cancelados as (
    update turnos t
       set estado = 'cancelado',
           motivo = coalesce(t.motivo, 'Duplicado (limpieza automática)')
      from _limpieza_duplicados d
     where t.id = d.turno_id
       and t.estado <> 'cancelado'
    returning t.id, t.centro_id
  ), eventos as (
    insert into turno_eventos (centro_id, turno_id, tipo, detalle, usuario_id)
    select c.centro_id, c.id, 'cancelado', 'Duplicado (limpieza automática)', null
    from cancelados c
    returning turno_id
  )
  update _limpieza_duplicados d
     set cancelado = true
    from eventos e
   where d.turno_id = e.turno_id;

  -- Restricción de la 0007, idéntica a la migración (idempotente).
  begin
    alter table turnos add constraint turnos_paciente_sin_solape
      exclude using gist (
        profesional_id with =,
        paciente_id with =,
        fecha with =,
        rango_horario (hora_inicio, hora_fin) with &&
      ) where (estado <> 'cancelado');
  exception when duplicate_table or duplicate_object then
    raise notice 'turnos_paciente_sin_solape ya existía.';
  end;
end $$;

commit;

-- Resultado: primera fila = estado de la 0007; después, cada turno de la
-- lista y qué se hizo (o se haría) con él.
select
  'Restricción turnos_paciente_sin_solape (0007): ' ||
    case when exists (
      select 1 from pg_constraint
      where conrelid = 'public.turnos'::regclass and conname = 'turnos_paciente_sin_solape'
    ) then 'APLICADA' else 'NO aplicada' end
    || ' · modo: ' || coalesce(current_setting('limpieza.aplicar', true), 'no')
    || ' · duplicados en la lista: ' || (select count(*) from _limpieza_duplicados)
                                   as que,
  null::date                       as fecha,
  null::text                       as horario,
  null::text                       as profesional,
  null::text                       as paciente,
  null::uuid                       as turno_id,
  null::timestamptz                as creado,
  null::text                       as estado_actual,
  null::boolean                    as tiene_observacion,
  null::uuid                       as se_conserva,
  0                                as orden
union all
select
  case when d.cancelado then 'SE CANCELÓ'
       when t.estado = 'cancelado' then 'ya estaba cancelado'
       else 'SE CANCELARÍA (modo prueba)' end,
  t.fecha,
  left(t.hora_inicio::text, 5) || '–' || left(t.hora_fin::text, 5),
  prof.nombre,
  pa.apellido || ', ' || pa.nombre,
  t.id,
  t.created_at,
  t.estado::text,
  exists (select 1 from observaciones ob where ob.turno_id = t.id),
  d.conserva,
  1
from _limpieza_duplicados d
join turnos t on t.id = d.turno_id
left join pacientes pa on pa.id = t.paciente_id
left join perfiles prof on prof.id = t.profesional_id
order by orden, fecha desc, horario, profesional, paciente, creado;
