-- ============================================================
-- instalar.sql — instalación COMPLETA para un proyecto de Supabase
-- NUEVO Y VACÍO. Se pega una sola vez en el SQL Editor
-- (Database -> SQL Editor -> New query) y se ejecuta.
--
-- Es la concatenación textual, en orden, de:
--   migrations/0001_esquema.sql
--   migrations/0002_rls.sql
--   migrations/0004_signup_y_reservas_publicas.sql
--   migrations/0005_vaciar_datos.sql
--   migrations/0006_capacidad_turnos_simultaneos.sql
--   migrations/0007_turno_paciente_sin_duplicado.sql
--   migrations/0008_kinesiologo_carga_para_cualquier_profesional.sql
--   migrations/0009_visibilidad_por_profesional.sql
--   migrations/0011_reservas_por_profesional.sql
--   migrations/0012_duracion_por_profesional.sql
--   migrations/0013_paciente_diagnostico_y_precauciones.sql
--   migrations/0014_endurecer_permisos.sql
--
-- NO incluye (a propósito):
--   - 0003_bootstrap.sql: alta manual del primer admin. Con 0004 ya no
--     hace falta: la primera vez que alguien entra con Google se le
--     crea su centro y queda como admin.
--   - 0010_centro_cik.sql: migración de datos de un centro puntual
--     (uuids fijos). No aplica a una instalación nueva.
--
-- Todo va en UNA transacción: si algo falla, no queda nada a medias.
-- (Por eso se sacaron el begin/commit propios de 0014: acá los pone
-- este archivo, al principio y al final.)
--
-- IMPORTANTE: NO correr esto sobre una base que ya está en uso. Repite
-- las migraciones viejas en orden (por ejemplo, 0001 vuelve a crear la
-- restricción anti-solape que 0006 saca, y en una base con turnos
-- compartidos eso falla), y entre medio deja políticas viejas por un
-- momento. Para una base existente se corren solo las migraciones que
-- falten, una por una (ver README).
--
-- Generado a partir de los archivos de migrations/: si cambia alguno,
-- regenerar este archivo en vez de editarlo a mano.
-- ============================================================

begin;



-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0001_esquema.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0001_esquema.sql - Estructura de datos
-- App de gestion para centros de kinesiologia
-- ============================================================

create extension if not exists "pgcrypto";
-- btree_gist: necesario para combinar "=" con "&&" en la restriccion anti-solape.
create extension if not exists "btree_gist";

-- ------------------------------------------------------------
-- Tipos
-- ------------------------------------------------------------
do $$ begin
  create type rol_usuario as enum ('admin', 'kinesiologo');
exception when duplicate_object then null; end $$;

do $$ begin
  -- confirmado   : turno vigente (UC-03)
  -- reprogramado : vigente, pero cambio de horario al menos una vez (UC-04)
  -- cancelado    : dado de baja (UC-04)
  -- realizado    : el paciente asistio (UC-05) - habilita observacion (UC-06)
  -- ausente      : el paciente no asistio (UC-05) - cuenta para ausentismo (UC-12)
  create type estado_turno as enum ('confirmado', 'reprogramado', 'cancelado', 'realizado', 'ausente');
exception when duplicate_object then null; end $$;

do $$ begin
  create type tipo_cobertura as enum ('particular', 'obra_social');
exception when duplicate_object then null; end $$;

-- Postgres no trae un tipo rango sobre "time": lo creamos para el anti-solape.
do $$ begin
  create type rango_horario as range (subtype = time);
exception when duplicate_object then null; end $$;

-- ------------------------------------------------------------
-- Centros (unidad de aislamiento: todo cuelga de aca)
-- ------------------------------------------------------------
create table if not exists centros (
  id                               uuid primary key default gen_random_uuid(),
  nombre                           text not null,
  -- UC-03: "Administrador (o Kinesiologo, si el centro lo permite)"
  kinesiologos_pueden_crear_turnos boolean not null default true,
  duracion_turno_min               smallint not null default 45
                                     check (duracion_turno_min between 10 and 240),
  created_at                       timestamptz not null default now()
);

-- ------------------------------------------------------------
-- Sedes (opcional; un centro puede tener una sola)
-- ------------------------------------------------------------
create table if not exists sedes (
  id         uuid primary key default gen_random_uuid(),
  centro_id  uuid not null references centros (id) on delete cascade,
  nombre     text not null,
  direccion  text,
  activa     boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists sedes_centro_idx on sedes (centro_id);

-- ------------------------------------------------------------
-- Perfiles: 1-a-1 con auth.users. Define centro y rol.
-- ------------------------------------------------------------
create table if not exists perfiles (
  id                    uuid primary key references auth.users (id) on delete cascade,
  centro_id             uuid not null references centros (id) on delete cascade,
  nombre                text not null,
  email                 text not null,
  rol                   rol_usuario not null default 'kinesiologo',
  especialidad          text,
  telefono              text,
  activo                boolean not null default true,
  debe_cambiar_password boolean not null default false,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now()
);
create index if not exists perfiles_centro_idx on perfiles (centro_id);
create unique index if not exists perfiles_email_key on perfiles (lower(email));

-- ------------------------------------------------------------
-- Pacientes (UC-08)
-- ------------------------------------------------------------
create table if not exists pacientes (
  id               uuid primary key default gen_random_uuid(),
  centro_id        uuid not null references centros (id) on delete cascade,
  nombre           text not null,
  apellido         text not null,
  dni              text,
  telefono         text,
  email            text,
  fecha_nacimiento date,
  cobertura        tipo_cobertura not null default 'particular',
  obra_social      text,
  nro_afiliado     text,
  notas            text,
  activo           boolean not null default true,
  created_by       uuid references perfiles (id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  -- Si es por obra social, hay que decir cual.
  constraint pacientes_obra_social_coherente check (
    cobertura = 'particular' or (obra_social is not null and length(trim(obra_social)) > 0)
  )
);
create index if not exists pacientes_centro_idx on pacientes (centro_id);
create index if not exists pacientes_busqueda_idx on pacientes (centro_id, lower(apellido), lower(nombre));
create unique index if not exists pacientes_dni_key on pacientes (centro_id, dni) where dni is not null;

-- ------------------------------------------------------------
-- Horarios de atencion (UC-09)
-- dia_semana: 0 = domingo ... 6 = sabado (igual que Date.getDay())
-- ------------------------------------------------------------
create table if not exists horarios_atencion (
  id             uuid primary key default gen_random_uuid(),
  centro_id      uuid not null references centros (id) on delete cascade,
  profesional_id uuid not null references perfiles (id) on delete cascade,
  sede_id        uuid references sedes (id) on delete set null,
  dia_semana     smallint not null check (dia_semana between 0 and 6),
  hora_inicio    time not null,
  hora_fin       time not null,
  created_at     timestamptz not null default now(),
  constraint horarios_rango_valido check (hora_fin > hora_inicio)
);
create index if not exists horarios_profesional_idx on horarios_atencion (profesional_id, dia_semana);

-- Dos franjas del mismo profesional y dia no pueden superponerse.
do $$ begin
  alter table horarios_atencion add constraint horarios_sin_solape
    exclude using gist (
      profesional_id with =,
      dia_semana with =,
      rango_horario (hora_inicio, hora_fin) with &&
    );
exception when duplicate_table then null; when duplicate_object then null; end $$;

-- ------------------------------------------------------------
-- Turnos (UC-03, UC-04, UC-05)
-- Guardamos fecha + hora por separado: sin ambiguedad de zona horaria.
-- ------------------------------------------------------------
create table if not exists turnos (
  id             uuid primary key default gen_random_uuid(),
  centro_id      uuid not null references centros (id) on delete cascade,
  profesional_id uuid not null references perfiles (id) on delete restrict,
  paciente_id    uuid not null references pacientes (id) on delete restrict,
  sede_id        uuid references sedes (id) on delete set null,
  fecha          date not null,
  hora_inicio    time not null,
  hora_fin       time not null,
  tipo_sesion    text not null default 'Kinesiologia',
  estado         estado_turno not null default 'confirmado',
  motivo         text,
  created_by     uuid references perfiles (id) on delete set null,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint turnos_rango_valido check (hora_fin > hora_inicio)
);
create index if not exists turnos_agenda_idx on turnos (centro_id, fecha, hora_inicio);
create index if not exists turnos_profesional_idx on turnos (profesional_id, fecha);
create index if not exists turnos_paciente_idx on turnos (paciente_id, fecha desc);

-- UC-03 excepcion: un profesional no puede tener dos turnos vigentes solapados.
-- Los cancelados quedan fuera, asi el horario se libera al cancelar.
do $$ begin
  alter table turnos add constraint turnos_sin_solape
    exclude using gist (
      profesional_id with =,
      fecha with =,
      rango_horario (hora_inicio, hora_fin) with &&
    ) where (estado <> 'cancelado');
exception when duplicate_table then null; when duplicate_object then null; end $$;

-- ------------------------------------------------------------
-- Eventos del turno (UC-04: "queda registrado el cambio")
-- ------------------------------------------------------------
create table if not exists turno_eventos (
  id         uuid primary key default gen_random_uuid(),
  centro_id  uuid not null references centros (id) on delete cascade,
  turno_id   uuid not null references turnos (id) on delete cascade,
  tipo       text not null,   -- creado | reprogramado | cancelado | realizado | ausente | observacion
  detalle    text,
  usuario_id uuid references perfiles (id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists turno_eventos_turno_idx on turno_eventos (turno_id, created_at desc);

-- ------------------------------------------------------------
-- Observaciones clinicas (UC-06) - una por turno realizado
-- ------------------------------------------------------------
create table if not exists observaciones (
  id                      uuid primary key default gen_random_uuid(),
  centro_id               uuid not null references centros (id) on delete cascade,
  turno_id                uuid not null unique references turnos (id) on delete cascade,
  paciente_id             uuid not null references pacientes (id) on delete cascade,
  profesional_id          uuid not null references perfiles (id) on delete restrict,
  evolucion               text not null,
  dolor_referido          smallint check (dolor_referido between 0 and 10),
  ejercicios_indicados    text,
  proxima_sesion_sugerida text,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);
create index if not exists observaciones_paciente_idx on observaciones (paciente_id, created_at desc);

-- ------------------------------------------------------------
-- updated_at automatico
-- ------------------------------------------------------------
create or replace function tocar_updated_at() returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.updated_at := now();
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['perfiles', 'pacientes', 'turnos', 'observaciones'] loop
    execute format('drop trigger if exists %I on %I', t || '_updated_at', t);
    execute format(
      'create trigger %I before update on %I
         for each row execute function tocar_updated_at()', t || '_updated_at', t);
  end loop;
end $$;


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0002_rls.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0002_rls.sql - Row Level Security
-- Regla de oro: un usuario solo ve y toca datos de SU centro (UC-01).
-- ============================================================

-- ------------------------------------------------------------
-- Helpers. Son SECURITY DEFINER a proposito: leen "perfiles"
-- sin pasar por RLS, evitando la recursion infinita de politicas.
-- ------------------------------------------------------------

-- Centro del usuario logueado. NULL si no tiene perfil o esta inactivo,
-- con lo cual todas las politicas de abajo lo dejan afuera.
create or replace function centro_actual() returns uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select p.centro_id from perfiles p where p.id = auth.uid() and p.activo;
$$;

create or replace function es_admin() returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select p.rol = 'admin' from perfiles p where p.id = auth.uid() and p.activo),
    false);
$$;

-- UC-03: el centro puede habilitar o no que los kinesiologos carguen turnos.
create or replace function centro_permite_turnos_kine() returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select c.kinesiologos_pueden_crear_turnos
       from centros c where c.id = centro_actual()),
    false);
$$;

revoke all on function centro_actual(), es_admin(), centro_permite_turnos_kine() from public;
grant execute on function centro_actual(), es_admin(), centro_permite_turnos_kine() to authenticated;

-- ------------------------------------------------------------
-- Activar RLS en todo (y sin excepciones para anon)
-- ------------------------------------------------------------
alter table centros           enable row level security;
alter table sedes             enable row level security;
alter table perfiles          enable row level security;
alter table pacientes         enable row level security;
alter table horarios_atencion enable row level security;
alter table turnos            enable row level security;
alter table turno_eventos     enable row level security;
alter table observaciones     enable row level security;

-- ------------------------------------------------------------
-- centros
-- ------------------------------------------------------------
drop policy if exists centros_select on centros;
create policy centros_select on centros for select to authenticated
  using (id = centro_actual());

drop policy if exists centros_update on centros;
create policy centros_update on centros for update to authenticated
  using (id = centro_actual() and es_admin())
  with check (id = centro_actual());

-- ------------------------------------------------------------
-- sedes
-- ------------------------------------------------------------
drop policy if exists sedes_select on sedes;
create policy sedes_select on sedes for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists sedes_admin on sedes;
create policy sedes_admin on sedes for all to authenticated
  using (centro_id = centro_actual() and es_admin())
  with check (centro_id = centro_actual() and es_admin());

-- ------------------------------------------------------------
-- perfiles
-- Todos ven a sus companeros de centro (hace falta para mostrar
-- "quien atiende" y para los filtros del admin, UC-11).
-- ------------------------------------------------------------
drop policy if exists perfiles_select on perfiles;
create policy perfiles_select on perfiles for select to authenticated
  using (centro_id = centro_actual());

-- Cada uno edita sus datos; el admin edita a cualquiera de su centro (UC-10).
drop policy if exists perfiles_update on perfiles;
create policy perfiles_update on perfiles for update to authenticated
  using (id = auth.uid() or (centro_id = centro_actual() and es_admin()))
  with check (centro_id = centro_actual());

-- El alta la hace el servidor con service_role (necesita crear el auth.user),
-- pero dejamos la politica por si se opera desde SQL con sesion de admin.
drop policy if exists perfiles_insert on perfiles;
create policy perfiles_insert on perfiles for insert to authenticated
  with check (centro_id = centro_actual() and es_admin());

-- ------------------------------------------------------------
-- pacientes (UC-07, UC-08) - cualquiera del centro los ve y los carga
-- ------------------------------------------------------------
drop policy if exists pacientes_select on pacientes;
create policy pacientes_select on pacientes for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists pacientes_insert on pacientes;
create policy pacientes_insert on pacientes for insert to authenticated
  with check (centro_id = centro_actual());

drop policy if exists pacientes_update on pacientes;
create policy pacientes_update on pacientes for update to authenticated
  using (centro_id = centro_actual())
  with check (centro_id = centro_actual());

-- Borrado fisico solo admin: normalmente se da de baja con activo = false.
drop policy if exists pacientes_delete on pacientes;
create policy pacientes_delete on pacientes for delete to authenticated
  using (centro_id = centro_actual() and es_admin());

-- ------------------------------------------------------------
-- horarios_atencion (UC-09) - cada profesional maneja los propios
-- ------------------------------------------------------------
drop policy if exists horarios_select on horarios_atencion;
create policy horarios_select on horarios_atencion for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists horarios_write on horarios_atencion;
create policy horarios_write on horarios_atencion for all to authenticated
  using (centro_id = centro_actual() and (profesional_id = auth.uid() or es_admin()))
  with check (
    centro_id = centro_actual()
    and (profesional_id = auth.uid() or es_admin())
    and exists (select 1 from perfiles p
                 where p.id = profesional_id and p.centro_id = centro_actual())
  );

-- ------------------------------------------------------------
-- turnos (UC-02, UC-03, UC-04, UC-05, UC-11)
-- Lectura: todo el centro, porque la ficha del paciente (UC-07) muestra
-- su historial completo, aunque lo haya atendido otro profesional.
-- Escritura: el profesional del turno, o el admin.
-- ------------------------------------------------------------
drop policy if exists turnos_select on turnos;
create policy turnos_select on turnos for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists turnos_insert on turnos;
create policy turnos_insert on turnos for insert to authenticated
  with check (
    centro_id = centro_actual()
    -- UC-03: admin siempre; kinesiologo solo para si mismo y si el centro lo permite.
    and (
      es_admin()
      or (profesional_id = auth.uid() and centro_permite_turnos_kine())
    )
    and exists (select 1 from perfiles p
                 where p.id = profesional_id and p.centro_id = centro_actual() and p.activo)
    and exists (select 1 from pacientes pa
                 where pa.id = paciente_id and pa.centro_id = centro_actual())
  );

drop policy if exists turnos_update on turnos;
create policy turnos_update on turnos for update to authenticated
  using (centro_id = centro_actual() and (profesional_id = auth.uid() or es_admin()))
  with check (centro_id = centro_actual() and (profesional_id = auth.uid() or es_admin()));

-- Sin politica de DELETE: los turnos se cancelan (UC-04), no se borran.

-- ------------------------------------------------------------
-- turno_eventos - bitacora de solo agregar
-- ------------------------------------------------------------
drop policy if exists turno_eventos_select on turno_eventos;
create policy turno_eventos_select on turno_eventos for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists turno_eventos_insert on turno_eventos;
create policy turno_eventos_insert on turno_eventos for insert to authenticated
  with check (centro_id = centro_actual() and usuario_id = auth.uid());

-- Sin UPDATE ni DELETE: la bitacora no se reescribe.

-- ------------------------------------------------------------
-- observaciones (UC-06)
-- Solo el profesional que atendio puede cargar la nota, y solo
-- si el turno esta marcado como realizado.
-- ------------------------------------------------------------
drop policy if exists observaciones_select on observaciones;
create policy observaciones_select on observaciones for select to authenticated
  using (centro_id = centro_actual());

drop policy if exists observaciones_insert on observaciones;
create policy observaciones_insert on observaciones for insert to authenticated
  with check (
    centro_id = centro_actual()
    and profesional_id = auth.uid()
    and exists (
      select 1 from turnos t
       where t.id = turno_id
         and t.centro_id = centro_actual()
         and t.profesional_id = auth.uid()
         and t.paciente_id = paciente_id
         and t.estado = 'realizado'
    )
  );

-- El autor puede corregir su propia nota.
drop policy if exists observaciones_update on observaciones;
create policy observaciones_update on observaciones for update to authenticated
  using (centro_id = centro_actual() and profesional_id = auth.uid())
  with check (centro_id = centro_actual() and profesional_id = auth.uid());


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0004_signup_y_reservas_publicas.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0004_signup_y_reservas_publicas.sql
--
-- 1. Columnas nuevas (reservas publicas, whatsapp, telefono, origen).
-- 2. Alta automatica de centro + perfil admin al crearse un auth.users
--    (signup por email/password y primer login con Google).
-- 3. API publica de reservas: tres funciones SECURITY DEFINER para el
--    rol anon. NO se abre ninguna politica RLS para anon: las tablas
--    siguen cerradas y toda la logica vive en estas funciones.
--
-- Correr DESPUES de 0001_esquema.sql y 0002_rls.sql. Es idempotente.
-- ============================================================


-- ============================================================
-- PARTE 1 - Columnas nuevas
-- ============================================================

alter table centros add column if not exists reservas_publicas           boolean not null default false;
alter table centros add column if not exists whatsapp_ingreso_automatico boolean not null default true;
alter table centros add column if not exists telefono                    text;
-- La app guarda fecha y hora "de pared", sin UTC. La base de Supabase
-- corre en UTC, asi que "hoy" y "ya paso" hay que calcularlos en la zona
-- del centro o a las 21:00 de Argentina el turno de manana ya es "hoy".
alter table centros add column if not exists zona_horaria text not null
  default 'America/Argentina/Buenos_Aires';

comment on column centros.reservas_publicas is
  'Si es false, /reservar?c=<id> queda cerrado y las RPC publicas no devuelven nada.';

alter table turnos add column if not exists origen text not null default 'centro';

do $$ begin
  alter table turnos add constraint turnos_origen_valido
    check (origen in ('centro', 'online'));
exception when duplicate_object then null; end $$;

comment on column turnos.origen is
  'centro = lo cargo el equipo desde el panel; online = lo saco el paciente sin login.';

-- El default del esquema decia 'Kinesiologia' (sin tilde) pero TIPOS_SESION
-- en dominio.ts usa 'Kinesiologia' con tilde: un turno insertado sin
-- tipo_sesion quedaba sin color en la agenda. Solo afecta filas nuevas.
alter table turnos alter column tipo_sesion set default 'Kinesiología';

-- Para el freno anti-spam por centro (ver reservar_turno_publico).
create index if not exists turnos_online_idx
  on turnos (centro_id, created_at desc) where origen = 'online';


-- ============================================================
-- PARTE 2 - Utilidades
-- ============================================================

-- Normaliza telefonos y DNI a solo digitos, para poder comparar
-- "11 5555-1234" con "1155551234" y "30.123.456" con "30123456".
create or replace function public.solo_digitos(p_texto text) returns text
language sql immutable strict parallel safe
as $$
  select pg_catalog.regexp_replace(p_texto, '[^0-9]', '', 'g')
$$;

-- Cast a uuid que devuelve null en vez de reventar. Lo usa el trigger de
-- auth.users: un metadato mal formado NUNCA debe abortar un signup.
create or replace function public.a_uuid(p_texto text) returns uuid
language plpgsql immutable strict parallel safe
as $$
begin
  return p_texto::uuid;
exception when others then
  return null;
end $$;

create index if not exists pacientes_telefono_idx
  on pacientes (centro_id, public.solo_digitos(telefono));
create index if not exists pacientes_dni_digitos_idx
  on pacientes (centro_id, public.solo_digitos(dni));

-- Cuantos dias para adelante se puede reservar online (DIAS_RESERVA_ONLINE).
create or replace function public.dias_reserva_online() returns integer
language sql immutable parallel safe
as $$ select 60 $$;

-- "Ahora" en la zona horaria del centro. Si zona_horaria quedara con un
-- valor invalido, cae al default en vez de romper la reserva.
create or replace function public.ahora_en_centro(p_centro_id uuid) returns timestamp
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_tz text;
  v_ts timestamp;
begin
  select nullif(btrim(c.zona_horaria), '') into v_tz from centros c where c.id = p_centro_id;
  begin
    v_ts := now() at time zone coalesce(v_tz, 'America/Argentina/Buenos_Aires');
  exception when others then
    v_ts := now() at time zone 'America/Argentina/Buenos_Aires';
  end;
  return v_ts;
end $$;

revoke all on function public.ahora_en_centro(uuid) from public;


-- ============================================================
-- PARTE 3 - Alta automatica al crearse un usuario de Auth
--
-- Dos caminos, y la diferencia entre uno y otro es de donde sale el
-- centro:
--
--   a) DUENIO (signUp con email/password, o primer login con Google):
--      centro nuevo + sede "Consultorio" + perfil admin + horarios
--      lunes a viernes 9-13 y 15-19.
--
--   b) INVITADO (el admin da de alta un profesional de SU centro con
--      la service_role key): perfil dentro del centro indicado, con el
--      rol indicado y debe_cambiar_password = true. Sin centro nuevo.
--
-- CLAVE DE SEGURIDAD: el caso (b) se decide MIRANDO raw_app_meta_data,
-- NUNCA raw_user_meta_data. raw_user_meta_data es lo que el navegador
-- manda en supabase.auth.signUp({ options: { data } }) - o sea, lo
-- controla el atacante. Si el trigger leyera centro_id/rol de ahi,
-- cualquiera podria registrarse con
--   signUp({ ..., options: { data: { centro_id: '<uuid ajeno>', rol: 'admin' } } })
-- y quedar como administrador del centro de otra persona.
-- raw_app_meta_data solo se puede escribir con la service_role key
-- (auth.admin.createUser({ app_metadata: ... })): GoTrue no acepta
-- app_metadata desde el endpoint publico de signup.
-- ============================================================

create or replace function public.handle_new_user() returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_meta      jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_app       jsonb := coalesce(new.raw_app_meta_data, '{}'::jsonb);
  v_email     text;
  v_nombre    text;
  v_centro_id uuid;
  v_sede_id   uuid;
  v_rol       rol_usuario;
begin
  -- Idempotencia: si ya tiene perfil (p. ej. lo creo 0003_bootstrap.sql
  -- a mano, o se reejecuta el trigger), no tocamos nada.
  if exists (select 1 from perfiles p where p.id = new.id) then
    return new;
  end if;

  -- perfiles.email es NOT NULL. Un alta sin email (telefono) no deberia
  -- pasar en esta app, pero no la dejamos abortar por eso.
  v_email := lower(coalesce(nullif(btrim(new.email), ''), new.id::text || '@sin-email.local'));

  -- Nombre: lo que mande el signUp, lo que mande Google, o el email.
  v_nombre := coalesce(
    nullif(btrim(v_app  ->> 'nombre'),    ''),
    nullif(btrim(v_meta ->> 'nombre'),    ''),
    nullif(btrim(v_meta ->> 'full_name'), ''),
    nullif(btrim(v_meta ->> 'name'),      ''),
    initcap(replace(split_part(v_email, '@', 1), '.', ' '))
  );
  v_nombre := left(v_nombre, 80);

  -- perfiles_email_key es unica sobre lower(email) en TODA la base. Si el
  -- email ya tiene perfil con otro auth.users.id (tipico: cuenta creada
  -- con password y despues login con Google sin que GoTrue vincule las
  -- identidades), abortamos el alta con un mensaje claro en vez de dejar
  -- un usuario de Auth huerfano y sin perfil.
  if exists (select 1 from perfiles p where lower(p.email) = v_email) then
    raise exception 'Ya existe un perfil con el email %', v_email
      using errcode = 'unique_violation';
  end if;

  -- ---------- (b) Invitado por un admin ----------
  v_centro_id := public.a_uuid(nullif(btrim(v_app ->> 'centro_id'), ''));

  if v_centro_id is not null and exists (select 1 from centros c where c.id = v_centro_id) then
    v_rol := case when lower(coalesce(v_app ->> 'rol', '')) = 'admin'
                  then 'admin' else 'kinesiologo' end::rol_usuario;

    insert into perfiles (id, centro_id, nombre, email, rol,
                          especialidad, telefono, activo, debe_cambiar_password)
    values (new.id, v_centro_id, v_nombre, v_email, v_rol,
            nullif(btrim(v_app ->> 'especialidad'), ''),
            nullif(btrim(v_app ->> 'telefono'), ''),
            true,
            -- solo false si el admin lo pide explicitamente
            lower(coalesce(v_app ->> 'debe_cambiar_password', 'true')) not in ('false', 'f', '0'));

    return new;
  end if;

  -- ---------- (a) Duenio de su propio centro ----------
  insert into centros (nombre)
  values ('Centro de ' || split_part(v_nombre, ' ', 1))
  returning id into v_centro_id;

  insert into sedes (centro_id, nombre)
  values (v_centro_id, 'Consultorio')
  returning id into v_sede_id;

  insert into perfiles (id, centro_id, nombre, email, rol,
                        especialidad, telefono, activo, debe_cambiar_password)
  values (new.id, v_centro_id, v_nombre, v_email, 'admin',
          null, null, true, false);

  -- Semana tipo por defecto: lunes a viernes, 9 a 13 y 15 a 19
  -- (mismo patron que 0003_bootstrap.sql y que registrarCuenta()).
  insert into horarios_atencion (centro_id, profesional_id, sede_id, dia_semana, hora_inicio, hora_fin)
  select v_centro_id, new.id, v_sede_id, d, h.desde, h.hasta
    from generate_series(1, 5) as d,
         (values ('09:00'::time, '13:00'::time),
                 ('15:00'::time, '19:00'::time)) as h(desde, hasta);

  return new;
end $$;

-- El OWNER importa: como postgres es dueño de las tablas de public, el
-- SECURITY DEFINER puede insertar sin que RLS lo frene.
do $$ begin
  alter function public.handle_new_user() owner to postgres;
exception when others then null; end $$;

revoke all on function public.handle_new_user() from public;

-- GoTrue inserta en auth.users con el rol supabase_auth_admin.
do $$ begin
  grant usage on schema public to supabase_auth_admin;
  grant execute on function public.handle_new_user() to supabase_auth_admin;
exception when undefined_object then null; end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();


-- ============================================================
-- PARTE 4 - API publica de reservas (rol anon)
--
-- Ninguna politica RLS nueva: anon no toca las tablas, solo estas tres
-- funciones. Todas exigen el uuid del centro (128 bits: no se enumera)
-- y todas verifican reservas_publicas.
-- ============================================================

-- Endurecimiento: Supabase, por default privileges, le da GRANT ALL sobre
-- las tablas nuevas de public a anon. Hoy lo unico que lo frena es que no
-- hay ninguna politica "to anon". Le sacamos tambien el grant, asi un
-- "disable row level security" accidental no expone nada.
revoke all on table
  centros, sedes, perfiles, pacientes,
  horarios_atencion, turnos, turno_eventos, observaciones
from anon;


-- ------------------------------------------------------------
-- 4.1 datosParaReservar()
-- Devuelve el minimo: nombre y duracion del centro, profesionales
-- activos CON horarios cargados, y sedes activas. Nunca emails,
-- nunca pacientes, nunca datos de otros centros.
-- ------------------------------------------------------------
create or replace function public.reserva_datos_centro(p_centro_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  c centros%rowtype;
  v_cerrado constant jsonb := jsonb_build_object(
    'centro', null, 'abierto', false,
    'profesionales', '[]'::jsonb, 'sedes', '[]'::jsonb);
begin
  if p_centro_id is null then
    return v_cerrado;
  end if;

  select * into c from centros where id = p_centro_id;
  if not found then
    return v_cerrado;
  end if;

  if not c.reservas_publicas then
    -- Lo minimo para el cartel "el centro cerro las reservas online".
    return jsonb_build_object(
      'centro', jsonb_build_object(
        'id', c.id, 'nombre', c.nombre,
        'duracion_turno_min', c.duracion_turno_min, 'telefono', null),
      'abierto', false,
      'profesionales', '[]'::jsonb,
      'sedes', '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'centro', jsonb_build_object(
      'id', c.id, 'nombre', c.nombre,
      'duracion_turno_min', c.duracion_turno_min, 'telefono', c.telefono),
    'abierto', true,
    'profesionales', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nombre', p.nombre, 'especialidad', p.especialidad)
             order by p.nombre)
        from perfiles p
       where p.centro_id = c.id
         and p.activo
         and exists (select 1 from horarios_atencion h
                      where h.profesional_id = p.id and h.centro_id = c.id)
    ), '[]'::jsonb),
    'sedes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', s.id, 'nombre', s.nombre,
               'direccion', s.direccion, 'activa', s.activa)
             order by s.nombre)
        from sedes s
       where s.centro_id = c.id and s.activa
    ), '[]'::jsonb)
  );
end $$;


-- ------------------------------------------------------------
-- 4.2 slotsPublicos()
-- Horas libres de un profesional en una fecha. Devuelve horas, no
-- turnos: el anonimo nunca ve una fila de la agenda.
-- Los nombres de salida (inicio, fin) coinciden con el tipo Franja.
-- ------------------------------------------------------------
create or replace function public.reserva_slots(
  p_centro_id      uuid,
  p_profesional_id uuid,
  p_fecha          date
)
returns table (inicio time, fin time)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_dur   integer;
  v_paso  interval;
  v_ahora timestamp;
  v_hoy   date;
  v_dow   smallint;
begin
  select c.duracion_turno_min into v_dur
    from centros c
   where c.id = p_centro_id and c.reservas_publicas;
  if v_dur is null then return; end if;

  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo) then
    return;
  end if;

  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;

  if p_fecha is null
     or p_fecha < v_hoy
     or p_fecha > v_hoy + public.dias_reserva_online() then
    return;
  end if;

  v_paso := make_interval(mins => v_dur);
  -- extract(dow) da 0 = domingo, igual que Date.getDay() y que dia_semana.
  v_dow  := extract(dow from p_fecha)::smallint;

  return query
  select g.arranca::time,
         (g.arranca + v_paso)::time
    from horarios_atencion h
    cross join lateral generate_series(
           p_fecha + h.hora_inicio,
           p_fecha + h.hora_fin - v_paso,
           v_paso) as g(arranca)
   where h.profesional_id = p_profesional_id
     and h.centro_id      = p_centro_id
     and h.dia_semana     = v_dow
     -- todavia no paso (equivalente a yaPaso(fecha, hora) === false)
     and g.arranca > v_ahora
     -- un slot que termina a las 24:00 daria un rango invalido
     and (g.arranca + v_paso)::time > g.arranca::time
     -- libre: mismo criterio que ESTADOS_VIGENTES y que turnos_sin_solape
     and not exists (
           select 1 from turnos t
            where t.profesional_id = p_profesional_id
              and t.fecha  = p_fecha
              and t.estado <> 'cancelado'
              and rango_horario(t.hora_inicio, t.hora_fin)
               && rango_horario(g.arranca::time, (g.arranca + v_paso)::time))
   order by 1;
end $$;


-- ------------------------------------------------------------
-- 4.3 reservarTurnoPublico()
-- Todo el alta en una sola transaccion. Devuelve { ok, id } o
-- { error }, con los mismos mensajes que la version local, para que
-- la UI no tenga que traducir codigos de Postgres.
-- ------------------------------------------------------------
create or replace function public.reservar_turno_publico(
  p_centro_id      uuid,
  p_profesional_id uuid,
  p_fecha          date,
  p_hora_inicio    time,
  p_sede_id        uuid    default null,
  p_nombre         text    default '',
  p_apellido       text    default '',
  p_telefono       text    default '',
  p_email          text    default null,
  p_dni            text    default null,
  p_cobertura      text    default 'particular',
  p_obra_social    text    default null,
  p_primera_vez    boolean default false,
  p_comentario     text    default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
declare
  -- Mensaje unico y vago para todo lo que podria delatar si una persona
  -- ya es paciente del centro (ficha inactiva, DNI de otra persona...).
  c_generico constant text := 'No pudimos tomar la reserva. Escribinos y lo vemos juntos.';
  -- Freno anti-spam por centro.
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
  -- ---------- centro ----------
  select * into c from centros where id = p_centro_id;
  if not found or not c.reservas_publicas then
    return jsonb_build_object('error',
      'Las reservas online de este centro están cerradas. Escribinos para coordinar tu turno.');
  end if;

  -- ---------- profesional ----------
  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo) then
    return jsonb_build_object('error', 'Ese profesional ya no está tomando turnos.');
  end if;

  -- ---------- sede (tiene que ser del mismo centro y estar activa) ----------
  if p_sede_id is not null
     and not exists (select 1 from sedes s
                      where s.id = p_sede_id
                        and s.centro_id = p_centro_id
                        and s.activa) then
    return jsonb_build_object('error', 'Esa sede ya no está disponible. Elegí otra.');
  end if;

  -- ---------- datos de contacto ----------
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
    v_obra_social := null;   -- respeta pacientes_obra_social_coherente
  end if;

  -- ---------- fecha y hora ----------
  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;
  v_paso  := make_interval(mins => c.duracion_turno_min);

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

  -- Dentro de una franja de atencion (equivale a estaEnHorarioDeAtencion).
  if v_hora_fin <= p_hora_inicio    -- cruzaria la medianoche
     or not exists (select 1 from horarios_atencion h
                     where h.profesional_id = p_profesional_id
                       and h.centro_id  = p_centro_id
                       and h.dia_semana = v_dow
                       and p_hora_inicio >= h.hora_inicio
                       and v_hora_fin    <= h.hora_fin) then
    return jsonb_build_object('error',
      'Ese horario no está entre los de atención. Elegí uno de los que aparecen libres.');
  end if;

  -- Tiene que ser exactamente uno de los slots que ofrecemos: eso valida
  -- de una sola vez el alineado a la grilla y que este libre.
  if not exists (select 1 from public.reserva_slots(p_centro_id, p_profesional_id, p_fecha) s
                  where s.inicio = p_hora_inicio) then
    return jsonb_build_object('error',
      'Justo te ganaron de mano ese horario. Elegí otro, por favor.');
  end if;

  -- ---------- freno anti-spam del centro ----------
  if (select count(*) from turnos t
       where t.centro_id = p_centro_id
         and t.origen = 'online'
         and t.created_at > now() - c_ventana_spam) >= c_max_online then
    return jsonb_build_object('error',
      'Estamos recibiendo muchas reservas en este momento. Probá de nuevo en unos minutos.');
  end if;

  -- Serializa las reservas de la misma persona (mismo telefono, mismo
  -- centro): sin esto, dos pedidos simultaneos esquivan los limites de
  -- "un turno por dia" y "3 vigentes". Se libera al terminar la transaccion.
  perform pg_advisory_xact_lock(hashtextextended(p_centro_id::text || '|' || v_tel, 0));

  -- ---------- paciente + turno, todo o nada ----------
  begin
    -- 1) por DNI (comparando solo digitos). Exigimos que el apellido
    --    coincida: si no, alguien con un DNI ajeno podria colgarle turnos
    --    a la ficha de otra persona.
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

    -- 2) por telefono + apellido dentro del mismo centro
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

    if v_pac_id is null then
      insert into pacientes (centro_id, nombre, apellido, dni, telefono, email,
                             cobertura, obra_social, activo)
      values (p_centro_id, v_nombre, v_apellido, v_dni, v_telefono, v_email,
              v_cobertura, v_obra_social, true)
      returning id into v_pac_id;
    else
      -- Completamos contacto solo si falta. A diferencia de la version
      -- local, NO pisamos telefono/email de una ficha existente: quien
      -- reserva no esta autenticado y no queremos que un tercero pueda
      -- reescribir los datos de contacto de un paciente real.
      update pacientes p
         set telefono = coalesce(nullif(btrim(p.telefono), ''), v_telefono),
             email    = coalesce(nullif(btrim(p.email),    ''), v_email)
       where p.id = v_pac_id;
    end if;

    -- Frenos por paciente (mismos que la version local).
    select count(*) filter (where t.fecha = p_fecha), count(*)
      into v_mismo_dia, v_vigentes
      from turnos t
     where t.paciente_id = v_pac_id
       and t.fecha >= v_hoy
       and t.estado <> 'cancelado';

    if v_mismo_dia > 0 then
      return jsonb_build_object('error', 'Ya tenés un turno reservado para ese día.');
    end if;
    if v_vigentes >= 3 then
      return jsonb_build_object('error',
        'Ya tenés varios turnos reservados. Escribinos si necesitás otro más.');
    end if;

    select count(*) into v_historial from turnos t where t.paciente_id = v_pac_id;
    v_tipo := case when p_primera_vez or v_historial = 0
                   then 'Ingreso' else 'Kinesiología' end;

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
    -- turnos_sin_solape: alguien reservo el mismo horario entre el
    -- chequeo y el insert. La constraint es el arbitro final.
    when exclusion_violation then
      return jsonb_build_object('error',
        'Justo te ganaron de mano ese horario. Elegí otro, por favor.');
    -- pacientes_dni_key en carrera, o cualquier otra colision.
    when unique_violation or check_violation then
      return jsonb_build_object('error', c_generico);
  end;

  return jsonb_build_object(
    'ok',  'Listo, tu turno quedó reservado.',
    'id',  v_turno_id,
    'tipo_sesion', v_tipo);
end $$;


-- ------------------------------------------------------------
-- Permisos: lo unico que el rol anon puede hacer en toda la base.
-- ------------------------------------------------------------
revoke all on function public.reserva_datos_centro(uuid)            from public;
revoke all on function public.reserva_slots(uuid, uuid, date)       from public;
revoke all on function public.reservar_turno_publico(
  uuid, uuid, date, time, uuid, text, text, text, text, text, text, text, boolean, text
) from public;

grant execute on function public.reserva_datos_centro(uuid)      to anon, authenticated, service_role;
grant execute on function public.reserva_slots(uuid, uuid, date) to anon, authenticated, service_role;
grant execute on function public.reservar_turno_publico(
  uuid, uuid, date, time, uuid, text, text, text, text, text, text, text, boolean, text
) to anon, authenticated, service_role;


-- ============================================================
-- PARTE 5 - Ajustes a politicas de 0002
-- El administrador tambien puede cargar/corregir la observacion
-- clinica de un turno de otro profesional de su centro.
-- ============================================================

drop policy if exists observaciones_insert on observaciones;
create policy observaciones_insert on observaciones for insert to authenticated
  with check (
    centro_id = centro_actual()
    and profesional_id = auth.uid()
    and exists (
      select 1 from turnos t
       where t.id = turno_id
         and t.centro_id = centro_actual()
         and t.paciente_id = paciente_id
         and t.estado = 'realizado'
         and (t.profesional_id = auth.uid() or es_admin())
    )
  );

drop policy if exists observaciones_update on observaciones;
create policy observaciones_update on observaciones for update to authenticated
  using (centro_id = centro_actual() and (profesional_id = auth.uid() or es_admin()))
  with check (centro_id = centro_actual() and (profesional_id = auth.uid() or es_admin()));


-- PostgREST cachea la firma de las funciones.
notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0005_vaciar_datos.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0005_vaciar_datos.sql
--
-- "Vaciar pacientes y turnos" (Configuracion) necesita borrar filas de
-- turnos/turno_eventos/observaciones, pero 0002_rls.sql a proposito no
-- da politica de DELETE sobre turnos ("se cancelan, no se borran"). Esta
-- funcion es la unica puerta para el borrado masivo que pide esa
-- pantalla: valida admin + su propio centro adentro, no expone nada
-- nuevo a traves de RLS.
-- ============================================================

create or replace function public.vaciar_datos_clinicos(p_centro_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
begin
  if p_centro_id is null or p_centro_id <> centro_actual() or not es_admin() then
    raise exception 'No autorizado.' using errcode = '42501';
  end if;

  delete from observaciones  where centro_id = p_centro_id;
  delete from turno_eventos  where centro_id = p_centro_id;
  delete from turnos         where centro_id = p_centro_id;
  delete from pacientes      where centro_id = p_centro_id;
end $$;

revoke all on function public.vaciar_datos_clinicos(uuid) from public;
grant execute on function public.vaciar_datos_clinicos(uuid) to authenticated;

notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0006_capacidad_turnos_simultaneos.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0006_capacidad_turnos_simultaneos.sql
--
-- Hasta acá, un profesional no podía tener dos turnos vigentes que se
-- solaparan ni un segundo (turnos_sin_solape, un EXCLUDE de Postgres).
-- Esto pasa a permitir varios pacientes en el mismo horario con el mismo
-- profesional, como una sala compartida:
--
--   - Hasta 4 turnos vigentes solapados por profesional+horario.
--   - De esos 4, como mucho 3 pueden ser de un tipo distinto de "Ingreso"
--     (los 3 "cupos generales"). El 4to lugar queda reservado: solo lo
--     puede ocupar un turno de tipo Ingreso.
--
-- Un EXCLUDE no puede expresar esta regla (no es "nunca se solapan", es
-- "hasta N, con una reserva por tipo"), así que se reemplaza por un
-- trigger que cuenta antes de cada insert/update, con un advisory lock
-- para que dos requests a la vez no se cuelen las dos.
--
-- Correr DESPUES de 0001..0005. Es idempotente.
-- ============================================================

alter table turnos drop constraint if exists turnos_sin_solape;


-- ------------------------------------------------------------
-- Constantes (mismo patrón que dias_reserva_online() de 0004).
-- ------------------------------------------------------------
create or replace function public.capacidad_turnos_simultaneos() returns integer
language sql immutable parallel safe
as $$ select 4 $$;

create or replace function public.cupos_generales_simultaneos() returns integer
language sql immutable parallel safe
as $$ select 3 $$;


-- ------------------------------------------------------------
-- Cuenta los turnos vigentes que se solapan con un rango dado, para un
-- profesional y fecha. security definer: la llaman tanto el trigger
-- (para cualquier insert/update) como las RPC públicas de reservas,
-- que no tienen acceso directo a la tabla turnos.
-- ------------------------------------------------------------
create or replace function public.turno_capacidad(
  p_profesional_id uuid,
  p_fecha          date,
  p_inicio         time,
  p_fin            time,
  p_excluir        uuid default null
)
returns table (total integer, no_ingreso integer)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select
    count(*)::int,
    count(*) filter (where t.tipo_sesion <> 'Ingreso')::int
  from turnos t
  where t.profesional_id = p_profesional_id
    and t.fecha = p_fecha
    and t.estado <> 'cancelado'
    and (p_excluir is null or t.id <> p_excluir)
    and rango_horario(t.hora_inicio, t.hora_fin) && rango_horario(p_inicio, p_fin);
$$;

revoke all on function public.turno_capacidad(uuid, date, time, time, uuid) from public;
grant execute on function public.turno_capacidad(uuid, date, time, time, uuid)
  to authenticated, service_role;


-- ------------------------------------------------------------
-- ¿Hay lugar para un turno de este tipo en este rango? Encapsula la
-- regla de capacidad (4 en total, 3 de "cupo general" + 1 reservado
-- para Ingreso) en un solo lugar, para que el trigger y las RPC
-- públicas no puedan desincronizarse.
-- ------------------------------------------------------------
create or replace function public.hay_lugar_turno(
  p_profesional_id uuid,
  p_fecha          date,
  p_inicio         time,
  p_fin            time,
  p_tipo_sesion    text,
  p_excluir        uuid default null
)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_total      integer;
  v_no_ingreso integer;
begin
  select c.total, c.no_ingreso into v_total, v_no_ingreso
    from public.turno_capacidad(p_profesional_id, p_fecha, p_inicio, p_fin, p_excluir) c;

  if v_total >= public.capacidad_turnos_simultaneos() then
    return false;
  end if;

  if p_tipo_sesion <> 'Ingreso' and v_no_ingreso >= public.cupos_generales_simultaneos() then
    return false;
  end if;

  return true;
end $$;

revoke all on function public.hay_lugar_turno(uuid, date, time, time, text, uuid) from public;
grant execute on function public.hay_lugar_turno(uuid, date, time, time, text, uuid)
  to authenticated, service_role;


-- ------------------------------------------------------------
-- Trigger: última palabra sobre la capacidad, para cualquier camino de
-- alta o reprogramación (panel o reserva pública), no solo lo que cada
-- código de aplicación llegue a chequear antes. El advisory lock evita
-- que dos inserts a la vez pasen el conteo juntos y se pasen del cupo.
-- ------------------------------------------------------------
create or replace function public.chequear_capacidad_turno() returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.estado = 'cancelado' then
    return new;
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(new.profesional_id::text || '|' || new.fecha::text, 0)
  );

  if not public.hay_lugar_turno(
    new.profesional_id, new.fecha, new.hora_inicio, new.hora_fin, new.tipo_sesion, new.id
  ) then
    raise exception 'Ese horario ya está completo.' using errcode = '23P01';
  end if;

  return new;
end $$;

drop trigger if exists turnos_capacidad on turnos;
create trigger turnos_capacidad
  before insert or update of profesional_id, fecha, hora_inicio, hora_fin, tipo_sesion, estado
  on turnos
  for each row execute function public.chequear_capacidad_turno();


-- ------------------------------------------------------------
-- reserva_slots(): un horario se ofrece como libre si queda lugar para
-- por lo menos un Ingreso (el chequeo exacto por tipo lo hace
-- reservar_turno_publico al confirmar, con hay_lugar_turno).
-- ------------------------------------------------------------
create or replace function public.reserva_slots(
  p_centro_id      uuid,
  p_profesional_id uuid,
  p_fecha          date
)
returns table (inicio time, fin time)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_dur   integer;
  v_paso  interval;
  v_ahora timestamp;
  v_hoy   date;
  v_dow   smallint;
begin
  select c.duracion_turno_min into v_dur
    from centros c
   where c.id = p_centro_id and c.reservas_publicas;
  if v_dur is null then return; end if;

  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo) then
    return;
  end if;

  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;

  if p_fecha is null
     or p_fecha < v_hoy
     or p_fecha > v_hoy + public.dias_reserva_online() then
    return;
  end if;

  v_paso := make_interval(mins => v_dur);
  v_dow  := extract(dow from p_fecha)::smallint;

  return query
  select g.arranca::time,
         (g.arranca + v_paso)::time
    from horarios_atencion h
    cross join lateral generate_series(
           p_fecha + h.hora_inicio,
           p_fecha + h.hora_fin - v_paso,
           v_paso) as g(arranca)
   where h.profesional_id = p_profesional_id
     and h.centro_id      = p_centro_id
     and h.dia_semana     = v_dow
     and g.arranca > v_ahora
     and (g.arranca + v_paso)::time > g.arranca::time
     -- Libre = queda lugar para al menos un Ingreso (capacidad total).
     and (select c.total from public.turno_capacidad(
            p_profesional_id, p_fecha, g.arranca::time, (g.arranca + v_paso)::time
          ) c) < public.capacidad_turnos_simultaneos()
   order by 1;
end $$;


-- ------------------------------------------------------------
-- reservar_turno_publico(): el chequeo final de lugar usa el tipo real
-- del turno (v_tipo), no el "está en la lista de reserva_slots" de
-- antes — eso solo alcanza para el cupo general.
-- ------------------------------------------------------------
create or replace function public.reservar_turno_publico(
  p_centro_id      uuid,
  p_profesional_id uuid,
  p_fecha          date,
  p_hora_inicio    time,
  p_sede_id        uuid    default null,
  p_nombre         text    default '',
  p_apellido       text    default '',
  p_telefono       text    default '',
  p_email          text    default null,
  p_dni            text    default null,
  p_cobertura      text    default 'particular',
  p_obra_social    text    default null,
  p_primera_vez    boolean default false,
  p_comentario     text    default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
declare
  c_generico constant text := 'No pudimos tomar la reserva. Escribinos y lo vemos juntos.';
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
                    and p.activo) then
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
  v_paso  := make_interval(mins => c.duracion_turno_min);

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

    if v_pac_id is null then
      insert into pacientes (centro_id, nombre, apellido, dni, telefono, email,
                             cobertura, obra_social, activo)
      values (p_centro_id, v_nombre, v_apellido, v_dni, v_telefono, v_email,
              v_cobertura, v_obra_social, true)
      returning id into v_pac_id;
    else
      update pacientes p
         set telefono = coalesce(nullif(btrim(p.telefono), ''), v_telefono),
             email    = coalesce(nullif(btrim(p.email),    ''), v_email)
       where p.id = v_pac_id;
    end if;

    select count(*) filter (where t.fecha = p_fecha), count(*)
      into v_mismo_dia, v_vigentes
      from turnos t
     where t.paciente_id = v_pac_id
       and t.fecha >= v_hoy
       and t.estado <> 'cancelado';

    if v_mismo_dia > 0 then
      return jsonb_build_object('error', 'Ya tenés un turno reservado para ese día.');
    end if;
    if v_vigentes >= 3 then
      return jsonb_build_object('error',
        'Ya tenés varios turnos reservados. Escribinos si necesitás otro más.');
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

  return jsonb_build_object(
    'ok',  'Listo, tu turno quedó reservado.',
    'id',  v_turno_id,
    'tipo_sesion', v_tipo);
end $$;

-- PostgREST cachea la firma de las funciones.
notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0007_turno_paciente_sin_duplicado.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0007_turno_paciente_sin_duplicado.sql
--
-- 0006 sacó turnos_sin_solape (un profesional no podía tener dos turnos
-- vigentes solapados) para permitir hasta 4 pacientes distintos en el
-- mismo horario. Efecto colateral: ya nada impedía que el MISMO paciente
-- quedara cargado dos veces en el mismo horario si el alta se disparaba
-- más de una vez (doble clic, reintento de red) — antes ese duplicado
-- lo frenaba de rebote la vieja restricción.
--
-- Esta es la regla que faltaba: un paciente no puede tener dos turnos
-- vigentes con el mismo profesional que se solapen, sin importar cuántos
-- otros pacientes compartan ese horario. No choca con la capacidad de
-- 0006 porque acá paciente_id también entra en la igualdad.
--
-- Correr DESPUES de 0001..0006. Es idempotente.
-- ============================================================

do $$ begin
  alter table turnos add constraint turnos_paciente_sin_solape
    exclude using gist (
      profesional_id with =,
      paciente_id with =,
      fecha with =,
      rango_horario (hora_inicio, hora_fin) with &&
    ) where (estado <> 'cancelado');
exception when duplicate_table then null; when duplicate_object then null; end $$;


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0008_kinesiologo_carga_para_cualquier_profesional.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0008_kinesiologo_carga_para_cualquier_profesional.sql
--
-- UC-03: hasta acá, un kinesiólogo (no admin) solo podía cargar turnos en
-- su propia agenda (profesional_id = auth.uid()). Con más de un
-- kinesiólogo en el centro, quieren poder cargarle un turno a un colega
-- (por ejemplo, para cubrirse la agenda entre ellas). Esto solo relaja
-- el INSERT: un kinesiólogo sigue sin poder tocar turnos ajenos ya
-- cargados (eso lo sigue frenando turnos_update, sin cambios).
--
-- Correr DESPUES de 0001..0007. Es idempotente.
-- ============================================================

drop policy if exists turnos_insert on turnos;
create policy turnos_insert on turnos for insert to authenticated
  with check (
    centro_id = centro_actual()
    -- admin siempre; kinesiólogo habilitado, para cualquier profesional
    -- activo del centro (chequeado abajo), no solo para sí mismo.
    and (es_admin() or centro_permite_turnos_kine())
    and exists (select 1 from perfiles p
                 where p.id = profesional_id and p.centro_id = centro_actual() and p.activo)
    and exists (select 1 from pacientes pa
                 where pa.id = paciente_id and pa.centro_id = centro_actual())
  );


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0009_visibilidad_por_profesional.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0009_visibilidad_por_profesional.sql
--
-- Hasta acá, dentro de un centro no había NINGUNA privacidad entre
-- profesionales: todas las políticas de SELECT eran solo
-- "centro_id = centro_actual()", así que cualquiera del centro veía los
-- turnos, los pacientes y las notas clínicas de todos. (Dato importante:
-- es_admin() no aparecía en ninguna política de SELECT — ser admin nunca
-- dio visibilidad, la visibilidad ya estaba abierta para todos.)
--
-- Con dos kinesiólogas compartiendo un centro, cada una tiene que ver
-- solo su agenda y sus pacientes, pero SÍ poder cargarle un turno a la
-- otra (y corregirlo si lo cargó mal). Entonces:
--
--   - "mío" en turnos = lo atiendo yo (profesional_id) o lo cargué yo
--     (created_by). Lo segundo no es opcional: crearTurno hace
--     .insert().select('id').single(), y Postgres valida la fila del
--     RETURNING contra la política de SELECT — si no le quedara visible
--     a quien lo cargó, el turno se guardaría y DESPUÉS tiraría error.
--   - marcar realizado/ausente y escribir la nota clínica quedan solo
--     para quien atiende: eso es registro clínico, no corrección de carga.
--   - admin sigue siendo autoridad de CONFIGURACIÓN (centro, sedes,
--     horarios, perfiles), nunca de datos ajenos.
--
-- Correr DESPUES de 0001..0008. Es idempotente.
-- ============================================================


-- ------------------------------------------------------------
-- 1) El trigger de capacidad, ANTES de cerrar la fuga
--
-- turno_capacidad() y hay_lugar_turno() (0006) están concedidas a
-- authenticated sin ningún control de centro ni de pertenencia:
-- cualquier usuario logueado podía consultar por API la ocupación de
-- cualquier profesional de cualquier otro centro.
--
-- Hay que cerrarlas, pero el orden importa: chequear_capacidad_turno()
-- es SECURITY INVOKER y las llama con los permisos del usuario, así que
-- revocar primero rompería toda alta de turnos con "permission denied".
-- Es solo lectura + raise: pasarla a definer no amplía nada.
-- ------------------------------------------------------------
alter function public.chequear_capacidad_turno() security definer;

do $$ begin
  alter function public.chequear_capacidad_turno() owner to postgres;
exception when others then null; end $$;

revoke execute on function
  public.turno_capacidad(uuid, date, time, time, uuid) from authenticated;
revoke execute on function
  public.hay_lugar_turno(uuid, date, time, time, text, uuid) from authenticated;
-- service_role las conserva. reserva_slots() y reservar_turno_publico()
-- son security definer de postgres: no se ven afectadas.


-- ------------------------------------------------------------
-- 2) Ocupación de una colega, para poder cargarle un turno
--
-- slotsDisponibles()/capacidadDisponible() leían turnos directo; con las
-- políticas de abajo verían cero turnos de la colega y ofrecerían
-- horarios ya ocupados. Esto devuelve SOLO rangos horarios y si el turno
-- es de tipo Ingreso (lo único que necesita la regla de capacidad de
-- 0006): ni el paciente, ni el tipo de sesión real, que en este dominio
-- es información clínica ("Traumatología — post-quirúrgico").
--
-- A diferencia de turno_capacidad(), sí está acotada al centro de quien
-- llama, y falla cerrada si centro_actual() es NULL.
-- ------------------------------------------------------------
create or replace function public.ocupacion_profesional(
  p_profesional_id uuid,
  p_fecha          date,
  p_excluir        uuid default null
)
returns table (hora_inicio time, hora_fin time, es_ingreso boolean)
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select t.hora_inicio, t.hora_fin, (t.tipo_sesion = 'Ingreso')
    from turnos t
   where public.centro_actual() is not null
     and t.centro_id      = public.centro_actual()
     and t.profesional_id = p_profesional_id
     and t.fecha          = p_fecha
     and t.estado <> 'cancelado'
     and (p_excluir is null or t.id <> p_excluir)
   order by t.hora_inicio, t.hora_fin;
$$;

revoke all on function public.ocupacion_profesional(uuid, date, uuid) from public;
grant execute on function public.ocupacion_profesional(uuid, date, uuid) to authenticated;


-- ------------------------------------------------------------
-- Ids de pacientes del centro con al menos un turno. Reemplaza el
-- conteo de pacientesConTurnoPrevio(), que con las políticas nuevas
-- marcaría como "primera sesión" a un paciente que solo atiende la
-- colega — y eso importa: un Ingreso consume el 4to cupo reservado
-- de 0006. Devuelve ids y nada más.
-- ------------------------------------------------------------
create or replace function public.pacientes_con_historial()
returns setof uuid
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select distinct t.paciente_id
    from turnos t
   where public.centro_actual() is not null
     and t.centro_id = public.centro_actual();
$$;

revoke all on function public.pacientes_con_historial() from public;
grant execute on function public.pacientes_con_historial() to authenticated;


-- ------------------------------------------------------------
-- 3) Helpers de pertenencia
--
-- Van como funciones (y no como subconsultas dentro de las políticas)
-- para que pacientes_select no dependa de que su predicado coincida
-- exactamente con el de turnos_select: una subconsulta a turnos dentro
-- de una política se evalúa TAMBIÉN bajo turnos_select, así que hoy
-- funcionaría solo por coincidencia. Con security definer eso deja de
-- ser una trampa para el próximo que las toque.
--
-- Las tres fallan cerradas: si centro_actual() es NULL (sin perfil, o
-- activo = false), "t.centro_id = NULL" nunca es verdadero.
-- ------------------------------------------------------------
create or replace function public.es_mi_turno(p_turno_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from turnos t
     where t.id        = p_turno_id
       and t.centro_id = public.centro_actual()
       and (t.profesional_id = auth.uid() or t.created_by = auth.uid()));
$$;

/** ¿Atendí yo esta sesión? No alcanza con haberla cargado. */
create or replace function public.atendi_turno(p_turno_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from turnos t
     where t.id        = p_turno_id
       and t.centro_id = public.centro_actual()
       and t.profesional_id = auth.uid());
$$;

create or replace function public.es_mi_paciente(p_paciente_id uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from turnos t
     where t.paciente_id = p_paciente_id
       and t.centro_id   = public.centro_actual()
       and (t.profesional_id = auth.uid() or t.created_by = auth.uid()));
$$;

revoke all on function public.es_mi_turno(uuid)     from public;
revoke all on function public.atendi_turno(uuid)    from public;
revoke all on function public.es_mi_paciente(uuid)  from public;
grant execute on function public.es_mi_turno(uuid)    to authenticated;
grant execute on function public.atendi_turno(uuid)   to authenticated;
grant execute on function public.es_mi_paciente(uuid) to authenticated;


-- ------------------------------------------------------------
-- 4) turnos
-- ------------------------------------------------------------
drop policy if exists turnos_select on turnos;
create policy turnos_select on turnos for select to authenticated
  using (
    centro_id = centro_actual()
    and (profesional_id = auth.uid() or created_by = auth.uid())
  );

-- Se cae el "or es_admin()": admin ya no es autoridad sobre la agenda de
-- otra. Queda quien atiende y quien lo cargó (para corregir su error).
drop policy if exists turnos_update on turnos;
create policy turnos_update on turnos for update to authenticated
  using (
    centro_id = centro_actual()
    and (profesional_id = auth.uid() or created_by = auth.uid())
  )
  with check (
    centro_id = centro_actual()
    and (profesional_id = auth.uid() or created_by = auth.uid())
  );

-- Igual que 0008, más created_by = auth.uid(): verdad en la bitácora, y
-- garantiza que la fila del RETURNING sea visible para quien la creó.
drop policy if exists turnos_insert on turnos;
create policy turnos_insert on turnos for insert to authenticated
  with check (
    centro_id = centro_actual()
    and created_by = auth.uid()
    and (es_admin() or centro_permite_turnos_kine())
    and exists (select 1 from perfiles p
                 where p.id = profesional_id and p.centro_id = centro_actual() and p.activo)
    and exists (select 1 from pacientes pa
                 where pa.id = paciente_id and pa.centro_id = centro_actual())
  );


-- ------------------------------------------------------------
-- 5) pacientes
--
-- update espeja select a propósito: si no, se podría escribir a ciegas
-- por id una ficha que no se puede leer.
-- ------------------------------------------------------------
drop policy if exists pacientes_select on pacientes;
create policy pacientes_select on pacientes for select to authenticated
  using (
    centro_id = centro_actual()
    and (created_by = auth.uid() or public.es_mi_paciente(id))
  );

drop policy if exists pacientes_insert on pacientes;
create policy pacientes_insert on pacientes for insert to authenticated
  with check (centro_id = centro_actual() and created_by = auth.uid());

drop policy if exists pacientes_update on pacientes;
create policy pacientes_update on pacientes for update to authenticated
  using (
    centro_id = centro_actual()
    and (created_by = auth.uid() or public.es_mi_paciente(id))
  )
  with check (
    centro_id = centro_actual()
    and (created_by = auth.uid() or public.es_mi_paciente(id))
  );

drop policy if exists pacientes_delete on pacientes;
create policy pacientes_delete on pacientes for delete to authenticated
  using (
    centro_id = centro_actual() and es_admin()
    and (created_by = auth.uid() or public.es_mi_paciente(id))
  );


-- ------------------------------------------------------------
-- 6) observaciones
--
-- atendi_turno() va incluido en el select para que el profesional del
-- turno vea la nota aunque la haya cargado otro (pasaba con el
-- "or es_admin()" de 0004): si no, el embed de observaciones en
-- SELECT_TURNO vuelve vacío, la UI ofrece "Cargar nota" y el insert
-- choca contra observaciones_turno_id_key.
-- ------------------------------------------------------------
drop policy if exists observaciones_select on observaciones;
create policy observaciones_select on observaciones for select to authenticated
  using (
    centro_id = centro_actual()
    and (profesional_id = auth.uid() or public.atendi_turno(turno_id))
  );

drop policy if exists observaciones_insert on observaciones;
create policy observaciones_insert on observaciones for insert to authenticated
  with check (
    centro_id = centro_actual()
    and profesional_id = auth.uid()
    and exists (select 1 from turnos t
                 where t.id = turno_id
                   and t.centro_id = centro_actual()
                   and t.paciente_id = paciente_id
                   and t.profesional_id = auth.uid()
                   and t.estado = 'realizado')
  );

drop policy if exists observaciones_update on observaciones;
create policy observaciones_update on observaciones for update to authenticated
  using      (centro_id = centro_actual() and profesional_id = auth.uid())
  with check (centro_id = centro_actual() and profesional_id = auth.uid());


-- ------------------------------------------------------------
-- 7) turno_eventos — la bitácora sigue al turno.
-- El insert queda igual: agregarEvento() no usa .select(), así que no
-- necesita poder ver la fila que acaba de escribir.
-- ------------------------------------------------------------
drop policy if exists turno_eventos_select on turno_eventos;
create policy turno_eventos_select on turno_eventos for select to authenticated
  using (centro_id = centro_actual() and public.es_mi_turno(turno_id));


-- ------------------------------------------------------------
-- Sin cambios y a propósito: perfiles_select, sedes_select,
-- horarios_select y centros_select siguen siendo de todo el centro.
-- Hacen falta para elegir a la colega, validar su franja horaria y
-- mostrar el autor de un evento, y no contienen datos clínicos.
-- centros_update, sedes_admin, horarios_write y perfiles_insert/update
-- siguen con es_admin(): es configuración, y son co-dueñas.
-- ------------------------------------------------------------


-- ------------------------------------------------------------
-- 8) created_by por defecto + índices para los predicados nuevos
--
-- El default es red de seguridad: un campo olvidado en un insert no
-- puede generar una fila invisible para todos. reservar_turno_publico()
-- pasa created_by => null explícito y corre como postgres, así que no
-- se ve afectada.
-- ------------------------------------------------------------
alter table pacientes alter column created_by set default auth.uid();
alter table turnos    alter column created_by set default auth.uid();

create index if not exists turnos_paciente_prof_idx    on turnos (paciente_id, profesional_id);
create index if not exists turnos_paciente_creador_idx on turnos (paciente_id, created_by);
create index if not exists turnos_creador_idx          on turnos (created_by, fecha);
create index if not exists pacientes_creador_idx       on pacientes (centro_id, created_by);


-- ------------------------------------------------------------
-- 9) "Vaciar datos" acotado a lo propio
--
-- vaciar_datos_clinicos(centro_id) (0005) borraba TODOS los turnos,
-- pacientes, eventos y observaciones del centro pidiendo solo es_admin().
-- Con dos co-dueñas admin, cualquiera podía borrar el historial completo
-- de la otra desde Configuración — sin siquiera poder verlo.
-- ------------------------------------------------------------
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
  if v_centro is null or v_uid is null then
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

revoke all on function public.vaciar_mis_datos_clinicos() from public;
grant execute on function public.vaciar_mis_datos_clinicos() to authenticated;

drop function if exists public.vaciar_datos_clinicos(uuid);


-- PostgREST cachea la firma de las funciones.
notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0011_reservas_por_profesional.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0011_reservas_por_profesional.sql
--
-- Hasta acá las reservas online eran un interruptor de todo el centro
-- (centros.reservas_publicas): al prenderlo quedaba publicada la agenda
-- de TODOS los profesionales activos que tuvieran horarios cargados. En
-- un centro compartido eso no sirve: una puede querer recibir reservas
-- online y la otra no.
--
-- Ahora son dos niveles:
--   - centros.reservas_publicas: la llave general del centro (admin).
--   - perfiles.acepta_reservas_online: cada profesional decide si su
--     propia agenda se publica. Arranca en false, así nadie queda
--     expuesto sin haberlo elegido.
--
-- Las tres funciones públicas de reserva pasan a exigir las dos cosas.
-- Los cuerpos de abajo son los que estaban vivos en la base, con el
-- chequeo nuevo agregado (generados desde pg_get_functiondef para no
-- introducir diferencias al recopiarlos a mano).
--
-- Correr DESPUES de 0010. Es idempotente.
-- ============================================================

alter table perfiles
  add column if not exists acepta_reservas_online boolean not null default false;

-- Backfill: se preserva el comportamiento actual. Donde el centro ya
-- tenía las reservas online prendidas, sus profesionales siguen
-- publicados; donde estaban apagadas (CIK), cada una lo prende cuando
-- quiera desde Configuración.
do $$ begin
  if not exists (select 1 from perfiles where acepta_reservas_online) then
    update perfiles p set acepta_reservas_online = true
     where exists (select 1 from centros c
                    where c.id = p.centro_id and c.reservas_publicas);
  end if;
end $$;


-- ------------------------------------------------------------
-- reserva_datos_centro
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reserva_datos_centro(p_centro_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c centros%rowtype;
  v_cerrado constant jsonb := jsonb_build_object(
    'centro', null, 'abierto', false,
    'profesionales', '[]'::jsonb, 'sedes', '[]'::jsonb);
begin
  if p_centro_id is null then
    return v_cerrado;
  end if;

  select * into c from centros where id = p_centro_id;
  if not found then
    return v_cerrado;
  end if;

  if not c.reservas_publicas then
    -- Lo minimo para el cartel "el centro cerro las reservas online".
    return jsonb_build_object(
      'centro', jsonb_build_object(
        'id', c.id, 'nombre', c.nombre,
        'duracion_turno_min', c.duracion_turno_min, 'telefono', null),
      'abierto', false,
      'profesionales', '[]'::jsonb,
      'sedes', '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'centro', jsonb_build_object(
      'id', c.id, 'nombre', c.nombre,
      'duracion_turno_min', c.duracion_turno_min, 'telefono', c.telefono),
    'abierto', true,
    'profesionales', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nombre', p.nombre, 'especialidad', p.especialidad)
             order by p.nombre)
        from perfiles p
       where p.centro_id = c.id
         and p.activo
         and p.acepta_reservas_online
         and exists (select 1 from horarios_atencion h
                      where h.profesional_id = p.id and h.centro_id = c.id)
    ), '[]'::jsonb),
    'sedes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', s.id, 'nombre', s.nombre,
               'direccion', s.direccion, 'activa', s.activa)
             order by s.nombre)
        from sedes s
       where s.centro_id = c.id and s.activa
    ), '[]'::jsonb)
  );
end $function$
;

-- ------------------------------------------------------------
-- reserva_slots
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reserva_slots(p_centro_id uuid, p_profesional_id uuid, p_fecha date)
 RETURNS TABLE(inicio time without time zone, fin time without time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_dur   integer;
  v_paso  interval;
  v_ahora timestamp;
  v_hoy   date;
  v_dow   smallint;
begin
  select c.duracion_turno_min into v_dur
    from centros c
   where c.id = p_centro_id and c.reservas_publicas;
  if v_dur is null then return; end if;

  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo
                    and p.acepta_reservas_online) then
    return;
  end if;

  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;

  if p_fecha is null
     or p_fecha < v_hoy
     or p_fecha > v_hoy + public.dias_reserva_online() then
    return;
  end if;

  v_paso := make_interval(mins => v_dur);
  v_dow  := extract(dow from p_fecha)::smallint;

  return query
  select g.arranca::time,
         (g.arranca + v_paso)::time
    from horarios_atencion h
    cross join lateral generate_series(
           p_fecha + h.hora_inicio,
           p_fecha + h.hora_fin - v_paso,
           v_paso) as g(arranca)
   where h.profesional_id = p_profesional_id
     and h.centro_id      = p_centro_id
     and h.dia_semana     = v_dow
     and g.arranca > v_ahora
     and (g.arranca + v_paso)::time > g.arranca::time
     -- Libre = queda lugar para al menos un Ingreso (capacidad total).
     and (select c.total from public.turno_capacidad(
            p_profesional_id, p_fecha, g.arranca::time, (g.arranca + v_paso)::time
          ) c) < public.capacidad_turnos_simultaneos()
   order by 1;
end $function$
;

-- ------------------------------------------------------------
-- reservar_turno_publico
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reservar_turno_publico(p_centro_id uuid, p_profesional_id uuid, p_fecha date, p_hora_inicio time without time zone, p_sede_id uuid DEFAULT NULL::uuid, p_nombre text DEFAULT ''::text, p_apellido text DEFAULT ''::text, p_telefono text DEFAULT ''::text, p_email text DEFAULT NULL::text, p_dni text DEFAULT NULL::text, p_cobertura text DEFAULT 'particular'::text, p_obra_social text DEFAULT NULL::text, p_primera_vez boolean DEFAULT false, p_comentario text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_generico constant text := 'No pudimos tomar la reserva. Escribinos y lo vemos juntos.';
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
  v_paso  := make_interval(mins => c.duracion_turno_min);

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

    if v_pac_id is null then
      insert into pacientes (centro_id, nombre, apellido, dni, telefono, email,
                             cobertura, obra_social, activo)
      values (p_centro_id, v_nombre, v_apellido, v_dni, v_telefono, v_email,
              v_cobertura, v_obra_social, true)
      returning id into v_pac_id;
    else
      update pacientes p
         set telefono = coalesce(nullif(btrim(p.telefono), ''), v_telefono),
             email    = coalesce(nullif(btrim(p.email),    ''), v_email)
       where p.id = v_pac_id;
    end if;

    select count(*) filter (where t.fecha = p_fecha), count(*)
      into v_mismo_dia, v_vigentes
      from turnos t
     where t.paciente_id = v_pac_id
       and t.fecha >= v_hoy
       and t.estado <> 'cancelado';

    if v_mismo_dia > 0 then
      return jsonb_build_object('error', 'Ya tenés un turno reservado para ese día.');
    end if;
    if v_vigentes >= 3 then
      return jsonb_build_object('error',
        'Ya tenés varios turnos reservados. Escribinos si necesitás otro más.');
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

  return jsonb_build_object(
    'ok',  'Listo, tu turno quedó reservado.',
    'id',  v_turno_id,
    'tipo_sesion', v_tipo);
end $function$
;


notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0012_duracion_por_profesional.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0012_duracion_por_profesional.sql
--
-- La duración de la sesión era un único valor del centro
-- (centros.duracion_turno_min), así que en un centro compartido las dos
-- profesionales quedaban atadas al mismo número aunque trabajen
-- distinto (Milagros usaba 60 minutos y Dolores 45).
--
-- Ahora cada una puede tener la suya: perfiles.duracion_turno_min, que
-- si queda en NULL cae en la del centro. El valor del centro sigue
-- siendo el default para quien no lo cambie.
--
-- Esto importa sobre todo en la reserva online, donde la grilla la
-- calcula la base: en el panel la duración ya se podía ajustar por turno
-- desde el formulario.
--
-- Los cuerpos de abajo son los que estaban vivos en la base con el
-- cambio aplicado (generados desde pg_get_functiondef para no
-- introducir diferencias al recopiarlos a mano).
--
-- Correr DESPUES de 0011. Es idempotente.
-- ============================================================

alter table perfiles
  add column if not exists duracion_turno_min integer;

do $$ begin
  alter table perfiles add constraint perfiles_duracion_razonable
    check (duracion_turno_min is null or duracion_turno_min between 10 and 240);
exception when duplicate_object then null; end $$;


-- ------------------------------------------------------------
-- reserva_datos_centro
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reserva_datos_centro(p_centro_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c centros%rowtype;
  v_cerrado constant jsonb := jsonb_build_object(
    'centro', null, 'abierto', false,
    'profesionales', '[]'::jsonb, 'sedes', '[]'::jsonb);
begin
  if p_centro_id is null then
    return v_cerrado;
  end if;

  select * into c from centros where id = p_centro_id;
  if not found then
    return v_cerrado;
  end if;

  if not c.reservas_publicas then
    -- Lo minimo para el cartel "el centro cerro las reservas online".
    return jsonb_build_object(
      'centro', jsonb_build_object(
        'id', c.id, 'nombre', c.nombre,
        'duracion_turno_min', c.duracion_turno_min, 'telefono', null),
      'abierto', false,
      'profesionales', '[]'::jsonb,
      'sedes', '[]'::jsonb);
  end if;

  return jsonb_build_object(
    'centro', jsonb_build_object(
      'id', c.id, 'nombre', c.nombre,
      'duracion_turno_min', c.duracion_turno_min, 'telefono', c.telefono),
    'abierto', true,
    'profesionales', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'nombre', p.nombre, 'especialidad', p.especialidad,
               'duracion_turno_min', coalesce(p.duracion_turno_min, c.duracion_turno_min))
             order by p.nombre)
        from perfiles p
       where p.centro_id = c.id
         and p.activo
         and p.acepta_reservas_online
         and exists (select 1 from horarios_atencion h
                      where h.profesional_id = p.id and h.centro_id = c.id)
    ), '[]'::jsonb),
    'sedes', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', s.id, 'nombre', s.nombre,
               'direccion', s.direccion, 'activa', s.activa)
             order by s.nombre)
        from sedes s
       where s.centro_id = c.id and s.activa
    ), '[]'::jsonb)
  );
end $function$
;

-- ------------------------------------------------------------
-- reserva_slots
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reserva_slots(p_centro_id uuid, p_profesional_id uuid, p_fecha date)
 RETURNS TABLE(inicio time without time zone, fin time without time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_dur   integer;
  v_paso  interval;
  v_ahora timestamp;
  v_hoy   date;
  v_dow   smallint;
begin
  select c.duracion_turno_min into v_dur
    from centros c
   where c.id = p_centro_id and c.reservas_publicas;
  if v_dur is null then return; end if;

  if not exists (select 1 from perfiles p
                  where p.id = p_profesional_id
                    and p.centro_id = p_centro_id
                    and p.activo
                    and p.acepta_reservas_online) then
    return;
  end if;

  -- Cada profesional puede tener su propia duración de sesión; si no la
  -- definió, queda la del centro (0012).
  select coalesce(p.duracion_turno_min, v_dur) into v_dur
    from perfiles p where p.id = p_profesional_id;

  v_ahora := public.ahora_en_centro(p_centro_id);
  v_hoy   := v_ahora::date;

  if p_fecha is null
     or p_fecha < v_hoy
     or p_fecha > v_hoy + public.dias_reserva_online() then
    return;
  end if;

  v_paso := make_interval(mins => v_dur);
  v_dow  := extract(dow from p_fecha)::smallint;

  return query
  select g.arranca::time,
         (g.arranca + v_paso)::time
    from horarios_atencion h
    cross join lateral generate_series(
           p_fecha + h.hora_inicio,
           p_fecha + h.hora_fin - v_paso,
           v_paso) as g(arranca)
   where h.profesional_id = p_profesional_id
     and h.centro_id      = p_centro_id
     and h.dia_semana     = v_dow
     and g.arranca > v_ahora
     and (g.arranca + v_paso)::time > g.arranca::time
     -- Libre = queda lugar para al menos un Ingreso (capacidad total).
     and (select c.total from public.turno_capacidad(
            p_profesional_id, p_fecha, g.arranca::time, (g.arranca + v_paso)::time
          ) c) < public.capacidad_turnos_simultaneos()
   order by 1;
end $function$
;

-- ------------------------------------------------------------
-- reservar_turno_publico
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.reservar_turno_publico(p_centro_id uuid, p_profesional_id uuid, p_fecha date, p_hora_inicio time without time zone, p_sede_id uuid DEFAULT NULL::uuid, p_nombre text DEFAULT ''::text, p_apellido text DEFAULT ''::text, p_telefono text DEFAULT ''::text, p_email text DEFAULT NULL::text, p_dni text DEFAULT NULL::text, p_cobertura text DEFAULT 'particular'::text, p_obra_social text DEFAULT NULL::text, p_primera_vez boolean DEFAULT false, p_comentario text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  c_generico constant text := 'No pudimos tomar la reserva. Escribinos y lo vemos juntos.';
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

    if v_pac_id is null then
      insert into pacientes (centro_id, nombre, apellido, dni, telefono, email,
                             cobertura, obra_social, activo)
      values (p_centro_id, v_nombre, v_apellido, v_dni, v_telefono, v_email,
              v_cobertura, v_obra_social, true)
      returning id into v_pac_id;
    else
      update pacientes p
         set telefono = coalesce(nullif(btrim(p.telefono), ''), v_telefono),
             email    = coalesce(nullif(btrim(p.email),    ''), v_email)
       where p.id = v_pac_id;
    end if;

    select count(*) filter (where t.fecha = p_fecha), count(*)
      into v_mismo_dia, v_vigentes
      from turnos t
     where t.paciente_id = v_pac_id
       and t.fecha >= v_hoy
       and t.estado <> 'cancelado';

    if v_mismo_dia > 0 then
      return jsonb_build_object('error', 'Ya tenés un turno reservado para ese día.');
    end if;
    if v_vigentes >= 3 then
      return jsonb_build_object('error',
        'Ya tenés varios turnos reservados. Escribinos si necesitás otro más.');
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

  return jsonb_build_object(
    'ok',  'Listo, tu turno quedó reservado.',
    'id',  v_turno_id,
    'tipo_sesion', v_tipo);
end $function$
;


notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0013_paciente_diagnostico_y_precauciones.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

-- ============================================================
-- 0013_paciente_diagnostico_y_precauciones.sql
--
-- Dos datos nuevos en la ficha del paciente, pedidos al cargar turnos:
--
--   - diagnostico : el diagnóstico de derivación. Antes iba mezclado en
--                   "notas administrativas".
--   - precauciones: alertas clínicas que tienen que saltar a la vista
--                   antes de atender (marcapasos, antecedente oncológico,
--                   embarazo, etc.). La app las muestra destacadas en la
--                   ficha, en el detalle del turno y en la agenda.
--
-- Las dos son texto libre y opcionales. La edad no necesita columna: se
-- calcula desde fecha_nacimiento, que ya existía.
--
-- Correr DESPUES de 0012. Es idempotente.
-- ============================================================

alter table pacientes
  add column if not exists diagnostico  text,
  add column if not exists precauciones text;

-- PostgREST cachea el esquema.
notify pgrst, 'reload schema';


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- >>> migrations/0014_endurecer_permisos.sql
-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>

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


commit;
