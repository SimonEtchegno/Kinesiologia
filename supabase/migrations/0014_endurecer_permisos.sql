-- ============================================================
-- 0014_endurecer_permisos.sql
--
-- CÓMO CORRERLA
--   1. ANTES: hacé un backup (Supabase -> Database -> Backups) o, como
--      mínimo, tené a mano supabase/revertir_0014.sql, que deshace
--      exactamente esta migración y deja todo como estaba con 0013.
--   2. Pegá este archivo entero en el SQL Editor de Supabase
--      (Database -> SQL Editor -> New query) y ejecutalo.
--   3. Todo va dentro de una única transacción (begin ... commit): si
--      algo falla, no queda nada a medias. Es re-ejecutable.
--   4. Al final hay consultas de verificación comentadas.
--
-- QUÉ CIERRA (todo sin cambiar la firma de ninguna función ni el
-- comportamiento de la app):
--
--   1. perfiles: un usuario podía hacerse admin, cambiarse el email (y
--      ocupar el de otra persona) o dar de baja a una colega por API,
--      porque perfiles_update no restringe columnas. -> trigger.
--   2. Privacidad entre profesionales (0009): cambiando paciente_id de un
--      turno propio se "adoptaba" la ficha de un paciente ajeno. -> el
--      paciente de un turno pasa a ser inmutable. Además turnos_insert
--      exige explícitamente que el paciente sea visible para quien carga.
--   3. Quien cargó un turno podía marcar realizado/ausente el turno de una
--      colega por API. -> solo la profesional del turno.
--   4. Reserva pública: no toca datos de contacto de fichas existentes,
--      no delata si un DNI/paciente ya existe o tiene turnos, no devuelve
--      el tipo de sesión, y exige que la hora caiga en la grilla.
--   5. EXECUTE de funciones internas: fuera para anon (y para
--      authenticated donde no hace falta).
--   6. turno_eventos_insert: solo sobre un turno propio (el que atiendo o
--      cargué), del propio centro.
--   7. vaciar_mis_datos_clinicos(): solo admin.
--
-- Correr DESPUES de 0001..0013.
-- ============================================================

begin;


-- ============================================================
-- 1) perfiles: columnas protegidas
--
-- perfiles_update (0002) deja que cada uno edite SU fila completa y que
-- el admin edite cualquier fila de su centro, sin mirar qué columnas.
-- En vez de tocar la política (y arriesgar el flujo de "Mis datos"), un
-- trigger BEFORE UPDATE frena solo las columnas sensibles:
--
--   - id, centro_id, email: nadie los cambia desde la API. El email es
--     la identidad (único en toda la base) y lo maneja Auth.
--   - rol, activo: solo un admin, y solo sobre OTRO perfil (así nadie se
--     auto-asciende, y un admin no puede dejar al centro sin admin
--     bajándose o desactivándose a sí mismo por error).
--
-- Lo que la app escribe hoy (configuracion/acciones.ts) sigue igual:
--   nombre, especialidad, telefono      (actualizarMisDatos)
--   debe_cambiar_password               (cambiarClave)
--   duracion_turno_min                  (actualizarMiDuracion)
--   acepta_reservas_online              (actualizarMisReservasOnline)
--
-- Solo aplica al rol "authenticated" (la API con sesión de usuario). El
-- SQL Editor (postgres), service_role (alta de profesionales con la
-- service key) y las funciones SECURITY DEFINER no pasan por este
-- control: current_user dentro de un trigger SECURITY INVOKER es el rol
-- que ejecuta la sentencia, y en una función definer es su dueño.
-- ============================================================
create or replace function public.proteger_columnas_perfil()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
begin
  if current_user <> 'authenticated' then
    return new;
  end if;

  if new.id is distinct from old.id then
    raise exception 'No se puede cambiar el identificador de un perfil.'
      using errcode = '42501';
  end if;

  if new.centro_id is distinct from old.centro_id then
    raise exception 'No se puede cambiar el centro de un perfil.'
      using errcode = '42501';
  end if;

  if new.email is distinct from old.email then
    raise exception 'El email de la cuenta no se puede cambiar desde acá.'
      using errcode = '42501';
  end if;

  if new.rol is distinct from old.rol or new.activo is distinct from old.activo then
    if old.id = auth.uid() then
      raise exception 'No podés cambiar tu propio rol ni darte de baja.'
        using errcode = '42501';
    end if;
    if not public.es_admin() then
      raise exception 'Solo un administrador puede cambiar el rol o dar de baja a un profesional.'
        using errcode = '42501';
    end if;
  end if;

  return new;
end $$;

drop trigger if exists perfiles_proteger_columnas on perfiles;
create trigger perfiles_proteger_columnas
  before update on perfiles
  for each row execute function public.proteger_columnas_perfil();


-- ============================================================
-- 2) y 3) turnos: paciente inmutable + realizado/ausente solo de quien
--          atiende
--
-- 2) turnos_update (0009) no restringe columnas: cambiando el paciente_id
--    de un turno propio por el de un paciente de la colega,
--    es_mi_paciente() pasaba a ser verdadero y se podía leer y editar su
--    ficha. La app nunca cambia el paciente de un turno (reprogramar toca
--    fecha/hora, cancelar toca estado/motivo, cambiar tipo toca
--    tipo_sesion), así que lo hacemos inmutable para la API.
--
-- 3) marcarTurno() ya exige profesional_id = quien marca, pero la base
--    no: quien CARGÓ el turno de una colega podía ponerle realizado o
--    ausente por API. Es registro clínico de quien atiende (0009). Se
--    frena también salir de realizado/ausente (reabrir un turno cerrado)
--    si no lo hace la profesional del turno; la app tampoco lo hace.
--
-- Misma regla que arriba: solo para el rol authenticated. Las funciones
-- SECURITY DEFINER (reserva pública, vaciar datos) y service_role pasan.
-- Es solo BEFORE UPDATE: los INSERT (crear turno, reserva online) no
-- pasan por acá.
-- ============================================================
create or replace function public.proteger_cambios_turno()
returns trigger
language plpgsql
security invoker
set search_path = public, pg_temp
as $$
begin
  if current_user <> 'authenticated' then
    return new;
  end if;

  if new.paciente_id is distinct from old.paciente_id then
    raise exception 'El paciente de un turno no se puede cambiar. Cancelalo y cargá uno nuevo.'
      using errcode = '42501';
  end if;

  if new.estado is distinct from old.estado
     and (new.estado in ('realizado', 'ausente') or old.estado in ('realizado', 'ausente'))
     and (old.profesional_id is distinct from auth.uid()
          or new.profesional_id is distinct from auth.uid()) then
    raise exception 'Solo la profesional que atiende el turno puede marcarlo como realizado o ausente.'
      using errcode = '42501';
  end if;

  return new;
end $$;

drop trigger if exists turnos_proteger_cambios on turnos;
create trigger turnos_proteger_cambios
  before update on turnos
  for each row execute function public.proteger_cambios_turno();


-- ------------------------------------------------------------
-- turnos_insert: el paciente tiene que ser visible para quien carga.
--
-- Hoy esto ya pasa de hecho, porque la subconsulta a pacientes de la
-- política se evalúa bajo pacientes_select (RLS se aplica también dentro
-- de las políticas). Lo dejamos escrito explícito para que no dependa de
-- esa coincidencia: si algún día se abre pacientes_select, cargarse un
-- turno con el paciente de otra no tiene que dar acceso a su ficha.
--
-- Flujo legítimo que se mantiene (0008): un kinesiólogo carga un turno
-- para CUALQUIER profesional activo del centro, con un paciente que él
-- ve (lo creó, lo atiende, o le cargó un turno) o con uno nuevo que da
-- de alta en el mismo paso (created_by = él). El formulario de turno
-- nuevo solo ofrece esos pacientes (buscarPacientes pasa por RLS).
--
-- Resto idéntico a 0009. auth.uid() y centro_actual() van envueltos en
-- (select ...) para que Postgres los evalúe una vez por sentencia.
-- ------------------------------------------------------------
drop policy if exists turnos_insert on turnos;
create policy turnos_insert on turnos for insert to authenticated
  with check (
    centro_id = (select public.centro_actual())
    and created_by = (select auth.uid())
    and ((select public.es_admin()) or (select public.centro_permite_turnos_kine()))
    and exists (select 1 from perfiles p
                 where p.id = profesional_id
                   and p.centro_id = (select public.centro_actual())
                   and p.activo)
    and exists (select 1 from pacientes pa
                 where pa.id = paciente_id
                   and pa.centro_id = (select public.centro_actual())
                   and (pa.created_by = (select auth.uid()) or public.es_mi_paciente(pa.id)))
  );


-- ============================================================
-- 4) Reserva pública: reservar_turno_publico()
--
-- Misma firma, mismos parámetros y mismos defaults que 0012 (la app la
-- llama por nombre de parámetro desde src/lib/reservas.ts). Cambios:
--
--   a) Ya no se actualiza teléfono/email de una ficha existente. Antes
--      se completaban si estaban vacíos; quien reserva no está
--      autenticado y no puede escribir en la ficha de otra persona.
--   b) Un único mensaje genérico para todo lo que delataba algo de un
--      paciente: DNI de otra persona, ficha dada de baja, "ya tenés un
--      turno ese día", "ya tenés varios turnos", choque de unicidad.
--      Y la respuesta de éxito ya no incluye tipo_sesion (que decía si
--      el paciente tenía historial): la app no lo lee — solo mira ok y
--      error — y en ResultadoReserva el campo es opcional.
--   c) La hora tiene que ser exactamente uno de los horarios que ofrece
--      reserva_slots() (grilla según la duración de la profesional,
--      dentro de su franja, futuro, con lugar). Antes se aceptaba
--      cualquier hora dentro de la franja, por ejemplo 10:07.
-- ============================================================
CREATE OR REPLACE FUNCTION public.reservar_turno_publico(p_centro_id uuid, p_profesional_id uuid, p_fecha date, p_hora_inicio time without time zone, p_sede_id uuid DEFAULT NULL::uuid, p_nombre text DEFAULT ''::text, p_apellido text DEFAULT ''::text, p_telefono text DEFAULT ''::text, p_email text DEFAULT NULL::text, p_dni text DEFAULT NULL::text, p_cobertura text DEFAULT 'particular'::text, p_obra_social text DEFAULT NULL::text, p_primera_vez boolean DEFAULT false, p_comentario text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  -- Un solo mensaje para todo lo que podría delatar si una persona ya es
  -- paciente del centro o qué turnos tiene (0014).
  c_generico constant text :=
    'No pudimos reservar ese horario. Si ya tenés un turno, comunicate con el centro.';
  c_max_online   constant integer  := 20;
  c_ventana_spam constant interval := interval '10 minutes';

  c centros%rowtype;

  v_ahora     timestamp;
  v_hoy       date;
  v_dow       smallint;
  v_paso      interval;
  v_hora_fin  time;

  v_nombre      text;
  v_apellido    text;
  v_telefono    text;
  v_tel         text;
  v_email       text;
  v_dni         text;
  v_cobertura   tipo_cobertura;
  v_obra_social text;
  v_comentario  text;

  v_pac_id     uuid;
  v_pac_activo boolean;
  v_pac_ape    text;

  v_mismo_dia integer;
  v_vigentes  integer;
  v_historial integer;
  v_tipo      text;
  v_turno_id  uuid;
begin
  select * into c from centros where id = p_centro_id;
  if not found or not c.reservas_publicas then
    return jsonb_build_object('error',
      'Las reservas online de este centro están cerradas. Escribinos para coordinar tu turno.');
  end if;

  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo
                    and p.acepta_reservas_online) then
    return jsonb_build_object('error', 'Ese profesional ya no está tomando turnos.');
  end if;

  if p_sede_id is not null
     and not exists (select 1 from sedes s
                      where s.id = p_sede_id
                        and s.centro_id = p_centro_id
                        and s.activa) then
    return jsonb_build_object('error', 'Esa sede ya no está disponible. Elegí otra.');
  end if;

  v_nombre   := left(btrim(coalesce(p_nombre,   '')), 80);
  v_apellido := left(btrim(coalesce(p_apellido, '')), 80);
  v_telefono := left(btrim(coalesce(p_telefono, '')), 40);
  v_tel      := public.solo_digitos(v_telefono);
  v_email    := lower(nullif(btrim(coalesce(p_email, '')), ''));
  v_dni      := nullif(public.solo_digitos(coalesce(p_dni, '')), '');
  v_comentario  := nullif(left(btrim(coalesce(p_comentario,  '')), 500), '');
  v_obra_social := nullif(left(btrim(coalesce(p_obra_social, '')),  80), '');

  if v_nombre = '' or v_apellido = '' then
    return jsonb_build_object('error', 'Poné tu nombre y tu apellido.');
  end if;
  if v_tel is null or length(v_tel) < 8 or length(v_tel) > 20 then
    return jsonb_build_object('error', 'Dejanos un teléfono de contacto válido.');
  end if;
  if v_email is not null and v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then
    return jsonb_build_object('error', 'Revisá el email: no parece válido.');
  end if;
  if v_dni is not null and (length(v_dni) < 6 or length(v_dni) > 12) then
    return jsonb_build_object('error', 'Revisá el DNI.');
  end if;

  if lower(coalesce(p_cobertura, 'particular')) = 'obra_social' then
    v_cobertura := 'obra_social';
    if v_obra_social is null then
      return jsonb_build_object('error', 'Decinos cuál es tu obra social.');
    end if;
  else
    v_cobertura   := 'particular';
    v_obra_social := null;
  end if;

  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;
  -- La duración es la de la profesional, con la del centro como respaldo (0012).
  v_paso  := make_interval(mins => coalesce(
               (select p.duracion_turno_min from perfiles p where p.id = p_profesional_id),
               c.duracion_turno_min));

  if p_fecha is null or p_hora_inicio is null then
    return jsonb_build_object('error', 'Elegí una fecha y un horario.');
  end if;
  if p_fecha < v_hoy then
    return jsonb_build_object('error', 'Esa fecha ya pasó.');
  end if;
  if p_fecha > v_hoy + public.dias_reserva_online() then
    return jsonb_build_object('error',
      'Por ahora se puede reservar hasta ' || public.dias_reserva_online() ||
      ' días para adelante.');
  end if;
  if (p_fecha + p_hora_inicio) <= v_ahora then
    return jsonb_build_object('error', 'Ese horario ya pasó. Elegí otro.');
  end if;

  v_hora_fin := (p_fecha + p_hora_inicio + v_paso)::time;
  v_dow      := extract(dow from p_fecha)::smallint;

  if v_hora_fin <= p_hora_inicio
     or not exists (select 1 from horarios_atencion h
                     where h.profesional_id = p_profesional_id
                       and h.centro_id  = p_centro_id
                       and h.dia_semana = v_dow
                       and p_hora_inicio >= h.hora_inicio
                       and v_hora_fin    <= h.hora_fin) then
    return jsonb_build_object('error',
      'Ese horario no está entre los de atención. Elegí uno de los que aparecen libres.');
  end if;

  -- (0014) Tiene que ser exactamente uno de los horarios que ofrece la
  -- página: misma grilla, misma duración y mismas reglas que
  -- reserva_slots(), que es de donde los saca la app.
  if not exists (select 1
                   from public.reserva_slots(p_centro_id, p_profesional_id, p_fecha) s
                  where s.inicio = p_hora_inicio) then
    return jsonb_build_object('error',
      'Ese horario ya no está disponible. Elegí uno de los que aparecen libres.');
  end if;

  if (select count(*) from turnos t
       where t.centro_id = p_centro_id
         and t.origen = 'online'
         and t.created_at > now() - c_ventana_spam) >= c_max_online then
    return jsonb_build_object('error',
      'Estamos recibiendo muchas reservas en este momento. Probá de nuevo en unos minutos.');
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_centro_id::text || '|' || v_tel, 0));

  begin
    if v_dni is not null then
      select p.id, p.activo, p.apellido
        into v_pac_id, v_pac_activo, v_pac_ape
        from pacientes p
       where p.centro_id = p_centro_id
         and public.solo_digitos(p.dni) = v_dni
       limit 1;

      if v_pac_id is not null and lower(btrim(v_pac_ape)) <> lower(v_apellido) then
        return jsonb_build_object('error', c_generico);
      end if;
    end if;

    if v_pac_id is null then
      select p.id, p.activo
        into v_pac_id, v_pac_activo
        from pacientes p
       where p.centro_id = p_centro_id
         and public.solo_digitos(p.telefono) = v_tel
         and lower(btrim(p.apellido)) = lower(v_apellido)
       limit 1;
    end if;

    if v_pac_id is not null and not v_pac_activo then
      return jsonb_build_object('error', c_generico);
    end if;

    -- (0014) Ficha existente: no se toca. Antes se completaban teléfono
    -- y email si estaban vacíos.
    if v_pac_id is null then
      insert into pacientes (centro_id, nombre, apellido, dni, telefono, email,
                             cobertura, obra_social, activo)
      values (p_centro_id, v_nombre, v_apellido, v_dni, v_telefono, v_email,
              v_cobertura, v_obra_social, true)
      returning id into v_pac_id;
    end if;

    select count(*) filter (where t.fecha = p_fecha), count(*)
      into v_mismo_dia, v_vigentes
      from turnos t
     where t.paciente_id = v_pac_id
       and t.fecha >= v_hoy
       and t.estado <> 'cancelado';

    -- (0014) Mismos límites que antes (uno por día, hasta 3 vigentes),
    -- pero con el mensaje genérico: no confirmamos qué turnos tiene.
    if v_mismo_dia > 0 or v_vigentes >= 3 then
      return jsonb_build_object('error', c_generico);
    end if;

    select count(*) into v_historial from turnos t where t.paciente_id = v_pac_id;
    v_tipo := case when p_primera_vez or v_historial = 0
                   then 'Ingreso' else 'Kinesiología' end;

    -- Chequeo final de lugar con el tipo real: el trigger es la última
    -- palabra (con su propio advisory lock por profesional+fecha), esto
    -- solo evita un insert que ya sabemos que va a fallar.
    if not public.hay_lugar_turno(p_profesional_id, p_fecha, p_hora_inicio, v_hora_fin, v_tipo) then
      return jsonb_build_object('error',
        'Justo se ocupó ese horario. Elegí otro, por favor.');
    end if;

    insert into turnos (centro_id, profesional_id, paciente_id, sede_id,
                        fecha, hora_inicio, hora_fin, tipo_sesion,
                        estado, motivo, origen, created_by)
    values (p_centro_id, p_profesional_id, v_pac_id, p_sede_id,
            p_fecha, p_hora_inicio, v_hora_fin, v_tipo,
            'confirmado', v_comentario, 'online', null)
    returning id into v_turno_id;

    insert into turno_eventos (centro_id, turno_id, tipo, detalle, usuario_id)
    values (p_centro_id, v_turno_id, 'reserva',
            'El paciente lo sacó desde la página pública' ||
            coalesce(' — ' || v_comentario, ''),
            null);

  exception
    when exclusion_violation then
      return jsonb_build_object('error',
        'Justo te ganaron de mano ese horario. Elegí otro, por favor.');
    when unique_violation or check_violation then
      return jsonb_build_object('error', c_generico);
  end;

  -- (0014) Sin tipo_sesion: delataba si el paciente ya tenía historial.
  return jsonb_build_object(
    'ok',  'Listo, tu turno quedó reservado.',
    'id',  v_turno_id);
end $function$
;


-- ============================================================
-- 5) EXECUTE sobre funciones internas
--
-- Ojo con un detalle de Supabase: sus "default privileges" le dan
-- EXECUTE explícito a anon, authenticated y service_role sobre toda
-- función nueva de public. Por eso los "revoke ... from public" de las
-- migraciones anteriores no le sacaban nada a anon: hay que nombrarlo.
--
-- Se mantienen (NO se tocan):
--   - reserva_datos_centro, reserva_slots, reservar_turno_publico:
--     la página pública /reservar (anon).
--   - pacientes_con_historial, ocupacion_profesional,
--     vaciar_mis_datos_clinicos: el panel (authenticated) vía .rpc().
--   - centro_actual, es_admin, centro_permite_turnos_kine, es_mi_turno,
--     atendi_turno, es_mi_paciente: las usan las políticas RLS, así que
--     authenticated NECESITA EXECUTE.
--   - solo_digitos, a_uuid: son puras y se usan en índices
--     (pacientes_telefono_idx, pacientes_dni_digitos_idx); no exponen
--     nada y no vale la pena el riesgo de tocarlas.
--   - funciones de trigger (tocar_updated_at, handle_new_user,
--     chequear_capacidad_turno, y las dos nuevas de arriba): no se
--     pueden llamar como RPC.
-- ============================================================

-- 5a) Capacidad: consultaban la ocupación de CUALQUIER profesional de
--     CUALQUIER centro sin control. Solo las usan funciones SECURITY
--     DEFINER (dueño postgres), que no dependen de estos permisos.
--     authenticated ya se había revocado en 0009; se repite por las dudas.
revoke all on function public.turno_capacidad(uuid, date, time, time, uuid)
  from public, anon, authenticated;
revoke all on function public.hay_lugar_turno(uuid, date, time, time, text, uuid)
  from public, anon, authenticated;

-- 5b) Hora del centro: solo la usan las funciones de reserva (definer).
revoke all on function public.ahora_en_centro(uuid) from public, anon, authenticated;

-- 5c) Constantes: inofensivas, pero internas. Nunca se les había sacado
--     el EXECUTE por defecto de PUBLIC. authenticated las conserva
--     explícitamente, por las dudas.
revoke all on function public.dias_reserva_online()          from public, anon;
revoke all on function public.capacidad_turnos_simultaneos() from public, anon;
revoke all on function public.cupos_generales_simultaneos()  from public, anon;
grant execute on function public.dias_reserva_online()          to authenticated, service_role;
grant execute on function public.capacidad_turnos_simultaneos() to authenticated, service_role;
grant execute on function public.cupos_generales_simultaneos()  to authenticated, service_role;

-- 5d) Helpers de políticas y RPC del panel: fuera anon, authenticated se
--     queda (se re-afirma el grant).
revoke all on function public.centro_actual()                from public, anon;
revoke all on function public.es_admin()                     from public, anon;
revoke all on function public.centro_permite_turnos_kine()   from public, anon;
revoke all on function public.es_mi_turno(uuid)              from public, anon;
revoke all on function public.atendi_turno(uuid)             from public, anon;
revoke all on function public.es_mi_paciente(uuid)           from public, anon;
revoke all on function public.ocupacion_profesional(uuid, date, uuid) from public, anon;
revoke all on function public.pacientes_con_historial()      from public, anon;
revoke all on function public.vaciar_mis_datos_clinicos()    from public, anon;

grant execute on function public.centro_actual()              to authenticated;
grant execute on function public.es_admin()                   to authenticated;
grant execute on function public.centro_permite_turnos_kine() to authenticated;
grant execute on function public.es_mi_turno(uuid)            to authenticated;
grant execute on function public.atendi_turno(uuid)           to authenticated;
grant execute on function public.es_mi_paciente(uuid)         to authenticated;
grant execute on function public.ocupacion_profesional(uuid, date, uuid) to authenticated;
grant execute on function public.pacientes_con_historial()    to authenticated;
grant execute on function public.vaciar_mis_datos_clinicos()  to authenticated;


-- ============================================================
-- 6) turno_eventos_insert: solo sobre un turno propio
--
-- Antes (0002) bastaba con centro_id = el mío y usuario_id = yo: se
-- podían agregar eventos a la bitácora de cualquier turno (incluso de
-- otro centro, poniendo mi centro_id con el turno_id ajeno).
-- es_mi_turno() exige que el turno sea de mi centro y que lo atienda o
-- lo haya cargado yo: son exactamente los casos en que la app llama a
-- agregarEvento() (crear, reprogramar, cancelar, cambiar tipo, marcar,
-- observación). La bitácora de la reserva online la escribe una función
-- SECURITY DEFINER, que no pasa por RLS.
-- ============================================================
drop policy if exists turno_eventos_insert on turno_eventos;
create policy turno_eventos_insert on turno_eventos for insert to authenticated
  with check (
    centro_id = (select public.centro_actual())
    and usuario_id = (select auth.uid())
    and public.es_mi_turno(turno_id)
  );


-- ============================================================
-- 7) vaciar_mis_datos_clinicos(): solo admin
--
-- Igual que 0009, con es_admin() en el chequeo de entrada. Borra solo
-- lo propio, pero es destructivo e irreversible: queda para admin.
-- ============================================================
create or replace function public.vaciar_mis_datos_clinicos()
returns void
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
declare
  v_centro uuid := public.centro_actual();
  v_uid    uuid := auth.uid();
begin
  if v_centro is null or v_uid is null or not public.es_admin() then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  delete from observaciones o
   where o.centro_id = v_centro and o.profesional_id = v_uid;

  delete from turno_eventos e
   where e.centro_id = v_centro
     and exists (select 1 from turnos t
                  where t.id = e.turno_id and t.profesional_id = v_uid);

  -- Las observaciones que otro haya cargado sobre mis turnos caen por
  -- cascada (observaciones.turno_id es on delete cascade).
  delete from turnos t
   where t.centro_id = v_centro and t.profesional_id = v_uid;

  -- Solo fichas mías que ya no le sirven a nadie: turnos.paciente_id es
  -- on delete restrict, así que una ficha con turnos de otra no se toca.
  delete from pacientes p
   where p.centro_id = v_centro and p.created_by = v_uid
     and not exists (select 1 from turnos t where t.paciente_id = p.id);
end $$;


-- PostgREST cachea la firma de las funciones.
notify pgrst, 'reload schema';

commit;


-- ============================================================
-- VERIFICACIÓN (opcional, correr aparte después del commit)
--
-- -- Triggers nuevos:
-- select tgname, tgrelid::regclass from pg_trigger
--  where tgname in ('perfiles_proteger_columnas', 'turnos_proteger_cambios');
--
-- -- Quién puede ejecutar cada función (anon solo debería aparecer en
-- -- reserva_datos_centro, reserva_slots, reservar_turno_publico,
-- -- solo_digitos y a_uuid, más las funciones de trigger):
-- select p.proname, r.rolname
--   from pg_proc p
--   join pg_namespace n on n.oid = p.pronamespace and n.nspname = 'public'
--   cross join (values ('anon'), ('authenticated')) r(rolname)
--  where has_function_privilege(r.rolname, p.oid, 'execute')
--  order by 1, 2;
--
-- -- Políticas reescritas:
-- select policyname, with_check from pg_policies
--  where policyname in ('turnos_insert', 'turno_eventos_insert');
-- ============================================================
