# Kinesio

Panel de gestión para centros de kinesiología: agenda, historial clínico de
pacientes y reportes, con una página pública **opcional** para que los
pacientes saquen turno online (apagada por defecto, ver "Turnos online").
No maneja pagos ni envía recordatorios automáticos — ver "Fuera de alcance"
al final.

Stack: **Next.js 16 (App Router) + Supabase (Auth + Postgres + RLS) +
Tailwind CSS v4**, pensado para deploy en Vercel.

## Puesta en marcha

### 1. Crear el proyecto en Supabase

En [supabase.com](https://supabase.com), creá un proyecto nuevo. Anotá, de
**Settings → API**:

- Project URL
- `anon` / `public` key

### 2. Correr las migraciones

Todo se corre a mano en el **SQL Editor** del proyecto (Database → SQL
Editor → New query).

**Proyecto nuevo (base vacía):** pegá y ejecutá `supabase/instalar.sql`.
Es la instalación completa y actual en un solo archivo y una sola
transacción: la concatenación, en orden, de las migraciones de abajo.

**Alternativa, paso a paso** — los archivos de `supabase/migrations/`, en
este orden:

1. `0001_esquema.sql` — tablas, tipos, restricciones.
2. `0002_rls.sql` — Row Level Security: cada centro solo ve sus propios
   datos (UC-01).
3. `0004_signup_y_reservas_publicas.sql` — alta automática de centro +
   perfil admin al primer ingreso, y las funciones públicas de reserva.
4. `0005_vaciar_datos.sql`
5. `0006_capacidad_turnos_simultaneos.sql` — hasta 4 turnos simultáneos por
   profesional (reemplaza el anti-solape de 0001).
6. `0007_turno_paciente_sin_duplicado.sql`
7. `0008_kinesiologo_carga_para_cualquier_profesional.sql`
8. `0009_visibilidad_por_profesional.sql` — cada profesional ve solo su
   agenda y sus pacientes.
9. `0011_reservas_por_profesional.sql`
10. `0012_duracion_por_profesional.sql`
11. `0013_paciente_diagnostico_y_precauciones.sql`
12. `0014_endurecer_permisos.sql` — ver "Seguridad: migración 0014".

Las que **no** van en una instalación nueva:

- `0003_bootstrap.sql`: alta manual del primer administrador. Ya no hace
  falta, porque la primera vez que alguien entra con Google se le crea su
  centro y queda como admin (0004). Sirve solo si querés crear el primer
  usuario a mano en **Authentication → Users → Add user** (con "Auto
  Confirm User"); en ese caso editá `email`, `nombre` y `centro` al
  principio del archivo y corrélo después de 0002.
- `0010_centro_cik.sql`: migración de datos de un centro puntual (con ids
  fijos). No aplica a ninguna otra base.

**Base que ya está en uso:** corré solo las migraciones que falten, de a
una y en orden. Nunca `instalar.sql` sobre una base con datos: repite
migraciones viejas (por ejemplo, 0001 vuelve a crear el anti-solape que
0006 sacó) y falla o deja políticas viejas a mitad de camino.

Opcional, para tener algo para mirar: `supabase/seed_demo.sql` carga
pacientes y ~8 semanas de turnos de ejemplo en el primer centro que
encuentre. No usar en producción.

### 3. Variables de entorno

```bash
cp .env.local.example .env.local
```

Completá `NEXT_PUBLIC_SUPABASE_URL` y `NEXT_PUBLIC_SUPABASE_ANON_KEY` con los
valores del paso 1.

### 4. Correr

```bash
npm install
npm run dev
```

Abrí `http://localhost:3000` y entrá con Google (la primera vez te crea el
centro y te deja como administrador), o con el usuario que creaste con
`0003_bootstrap.sql`.

## Deploy en Vercel

Importá el repo, cargá las mismas dos variables de entorno en
**Settings → Environment Variables**, y deployá. No hace falta configuración
adicional: las migraciones corren una sola vez, del lado de Supabase.

## Estructura

```
supabase/
  migrations/             Esquema, RLS y cambios, en orden (SQL, se corre a mano)
  instalar.sql            Todo junto, para un proyecto nuevo
  revertir_0014.sql       Deshace la migración 0014
src/lib/
  dominio.ts              Tipos y etiquetas del dominio
  fechas.ts                Utilidades de fecha/hora (sin conversión a UTC)
  datos.ts                 Todas las consultas a Supabase
  agenda.ts                 Layout de la grilla semanal
  sesion.ts                 Sesión del usuario + su centro
  reservas.ts                Envoltorio de las RPC públicas de /reservar
  supabase/                 Clientes de Supabase (navegador, servidor)
src/app/
  login/                     UC-01
  (panel)/                   Rutas protegidas (exigen sesión)
    agenda/                    UC-02, UC-05, UC-11
    turnos/                     UC-03, UC-04, UC-06
    pacientes/                   UC-07, UC-08
    reportes/                     UC-12 (+ export CSV)
    configuracion/                 UC-09
  cambiar-clave/              Primer ingreso de una cuenta creada por el admin
```

## Cuentas y permisos

Desde `/login`, **"Continuar con Google" crea una cuenta la primera vez**
que alguien entra con una cuenta de Google que todavía no tiene perfil. No
hay alta por email/contraseña: se sacó porque dependía del mail de
confirmación, poco confiable en un proyecto de Supabase sin SMTP propio
configurado (ver "Decisiones de diseño"). Toda cuenta creada así entra
como **administrador** del centro, o sea que puede:

- ver y cargar turnos en su agenda, y cargarle turnos a otra profesional
  del centro,
- marcar realizado/ausente y cargar la observación clínica de los turnos
  que atiende ella (eso es solo de quien atiende, aunque el turno lo haya
  cargado otra),
- dar de alta pacientes, sedes y horarios,
- tocar la configuración del centro, dar de baja o cambiar el rol de
  otras cuentas del centro, y ver los reportes.

Ser admin es autoridad de **configuración**, no de datos: dentro de un
centro cada profesional ve solo su agenda y sus pacientes (0009), sea o no
admin.

Al registrarse quedan cargados los horarios de atención de lunes a viernes
(9–13 y 15–19), editables en Configuración → Horarios.

**Cada cuenta que se registra arranca su propio centro**, aislado de los
demás: no comparte pacientes, turnos, horarios ni configuración con otras
cuentas. El aislamiento por `centro_id` lo hace Postgres vía RLS (ver
"Aislamiento por centro" más abajo), no el código de la app.

## Turnos online (reservas sin login)

En Configuración → Turnos online, el administrador elige entre:

- **Los turnos los cargo yo** (por defecto): la agenda solo recibe lo que
  carga el centro.
- **Los pacientes pueden sacar turno online**: se habilita una página
  pública, sin usuario ni contraseña, en `/reservar?c=<id del centro>` (el
  link exacto se muestra ahí mismo, con un botón para copiarlo). El paciente
  elige profesional, sede, día y uno de los horarios que están realmente
  libres; el turno entra directo en la agenda del profesional, marcado como
  **origen "online"** (se ve en el detalle del turno y en la vista día, con
  la etiqueta "Reservado online"). Si es la primera vez del paciente en el
  centro, o tildó "Es mi primera vez", el tipo de sesión queda en `Ingreso`.
  Las reglas de anti-solape y horario de atención son las mismas que al
  cargar un turno desde el panel — un paciente no puede reservar un horario
  ocupado ni fuera de la franja de atención.

Hacen falta dos llaves: la del centro (admin, Configuración → Turnos
online del centro) y la de cada profesional, que decide si su propia
agenda se publica (0011). La duración de cada turno online es la de la
profesional, o la del centro si no definió una (0012).

La página pública corre sin sesión, así que no puede pasar por RLS: llama
tres funciones SQL `security definer` (`reserva_datos_centro`,
`reserva_slots`, `reservar_turno_publico`; creadas en 0004, versión
vigente en 0012 y, para `reservar_turno_publico`, en 0014) que exponen lo
mínimo al rol `anon` y validan todo del lado del servidor: el horario
tiene que ser exactamente uno de los que ofrece la página, la reserva no
modifica los datos de una ficha que ya existe, y los rechazos que
podrían delatar si alguien ya es paciente usan un único mensaje genérico.
Son las **únicas** funciones que el rol `anon` puede ejecutar.
`src/lib/reservas.ts` es el envoltorio en TypeScript que las llama.

## WhatsApp

No hay envío automático real: eso requiere la API de WhatsApp Business
(Meta) con plantillas aprobadas y un servidor propio, fuera del alcance de
esta app. Lo que hace `src/lib/whatsapp.ts` es armar el número y el mensaje
y abrir `wa.me/...` con el texto ya escrito — el envío lo confirma la
persona con un toque, y puede editar el mensaje antes de mandarlo
(`EnviarWhatsApp.tsx`).

- El botón de WhatsApp está disponible **para cualquier turno** (en su
  detalle) y **en la ficha de cada paciente**, sin condición de tipo o rol.
- Si en Configuración → WhatsApp está activo "Al cargar o reprogramar un
  turno, preparar el WhatsApp de aviso" (por defecto sí), al guardar
  cualquier turno nuevo o reprogramarlo se intenta abrir WhatsApp solo con
  el mensaje que corresponda: de bienvenida (fecha, hora, profesional, qué
  llevar) si es un `Ingreso`, de confirmación para cualquier otro tipo
  nuevo, o de aviso del cambio de horario al reprogramar; si el navegador
  bloquea la ventana emergente, queda el botón a mano para abrirla.
- Los mensajes de ingreso, recordatorio y reprogramación son plantillas de texto en
  `mensajeIngreso` / `mensajeTurno` / `mensajeReprogramado` — se editan ahí si hace falta cambiar la
  redacción.

## Tipos de sesión y colores de la agenda

Cada turno tiene un tipo de sesión, y cada tipo tiene su color en la agenda
(`TIPOS_SESION` en `src/lib/dominio.ts`). Están agrupados en:

- **Ingreso y controles** (violetas) — `Ingreso` (violeta), `Control /
  reevaluación` (lila intenso) y el viejo `Primera consulta / evaluación`
  (lila, ya no se ofrece).
- **Traumatología** (fucsias y naranjas) — general (fucsia), columna (fucsia
  intenso), miembro superior (naranja), miembro inferior (rosa chicle) y
  post-quirúrgico (naranja intenso).
- **Otras especialidades** — kinesiología general (cian intenso),
  respiratoria (cian), deportiva (lima intenso), neurológica (índigo), terapia
  manual (verde azulado), drenaje linfático (azul) y reeducación postural
  (lima).

Los colores **ámbar, rojo/rosa, gris y verde turquesa quedan reservados para
los estados** del turno, así que ningún tipo de sesión los usa.

En la grilla semanal el **color del bloque (relleno y barra de la izquierda)
es el tipo de sesión**, y el **estado se reconoce por la forma**, no por el
color:

| Estado | Cómo se ve en el bloque |
| --- | --- |
| Confirmado | sin marca (es el estado normal) |
| Reprogramado | marca redonda ámbar con un reloj |
| Realizado | marca redonda turquesa con ✓ |
| Ausente | marca redonda roja con ✕ |
| Cancelado | bloque atenuado y rayado, barra gris, nombre tachado y círculo tachado |

El mismo ícono aparece en la etiqueta de estado del detalle del turno, de la
vista Día y de la ficha del paciente. Abajo de la agenda hay una referencia
con los colores que están a la vista y las marcas de estado. Al cargar un
turno, si el paciente no tiene turnos previos el tipo viene marcado como
`Ingreso`; si hace falta corregirlo después, se cambia desde el detalle del
turno y queda registrado en la bitácora.

Agregar o cambiar un color es tocar un solo lugar: la lista `TIPOS_SESION`.
El campo `valor` es lo que se guarda en el turno, así que no conviene
editarlo en tipos ya usados (los tipos viejos que ya no están en la lista
siguen mostrándose, en gris).

## Decisiones de diseño

- **Aislamiento por centro**: no depende de que el código recuerde filtrar
  por `centro_id` — lo hace Postgres vía RLS. Aunque una consulta se
  olvidara el filtro, la base no devolvería datos de otro centro.
- **Anti-solape de turnos**: una restricción `EXCLUDE` de Postgres impide
  guardar dos turnos vigentes superpuestos para el mismo profesional, a
  nivel de base — no solo en el formulario.
- **Baja lógica**: pacientes y profesionales se dan de baja (`activo =
  false`), nunca se borran. El historial clínico se conserva siempre.
- **Bitácora del turno**: cada cambio de estado queda en `turno_eventos`,
  visible en el detalle del turno (quién, cuándo, qué cambió).
- **Alta de cuenta solo con Google**: no hay registro por email/contraseña.
  Supabase exige confirmar el email antes de dejar entrar a una cuenta
  nueva, y el mailer compartido que trae por defecto (sin SMTP propio
  configurado) tiene un límite muy bajo de envíos — el registro por email
  quedaba roto la mayor parte del tiempo.

## Seguridad: migración 0014

`supabase/migrations/0014_endurecer_permisos.sql` cierra permisos que la
base dejaba abiertos aunque la app no los usara (alguien con sesión
podía hacerlo llamando a la API de Supabase directo):

- **Perfiles**: nadie puede cambiarse el rol, el email, el centro ni darse
  de baja. Cambiar rol o activo de otra cuenta queda solo para un admin del
  mismo centro. "Mis datos", la contraseña, la duración propia y las
  reservas online propias siguen igual.
- **Turnos**: el paciente de un turno ya no se puede cambiar (así se
  "adoptaba" la ficha de un paciente de otra profesional), y solo la
  profesional del turno puede marcarlo realizado/ausente o reabrirlo.
  Cargar un turno exige que el paciente sea uno que quien carga puede ver
  (ya pasaba de hecho por RLS; ahora está explícito).
- **Bitácora** (`turno_eventos`): solo se agregan eventos a turnos propios
  (que atiendo o que cargué) del propio centro.
- **Reserva pública**: ver "Turnos online" — grilla obligatoria, no toca
  fichas existentes, mensaje genérico, y ya no devuelve el tipo de sesión.
- **Funciones internas** (`turno_capacidad`, `hay_lugar_turno`,
  `ahora_en_centro`, constantes y helpers de RLS): sin EXECUTE para `anon`;
  las de capacidad y hora, tampoco para `authenticated`.
- **"Vaciar mis pacientes y turnos"** (`vaciar_mis_datos_clinicos`): solo
  admin.

Se aplica corriendo el archivo entero en el SQL Editor; va en una sola
transacción y se puede volver a correr. Antes, hacé un backup
(Database → Backups) o tené a mano el script de vuelta atrás.

**Cómo revertirla:** correr `supabase/revertir_0014.sql` en el SQL Editor.
Saca los dos triggers nuevos y restaura textualmente las políticas
(`turnos_insert` de 0009, `turno_eventos_insert` de 0002), las funciones
(`vaciar_mis_datos_clinicos` de 0009, `reservar_turno_publico` de 0012) y
los permisos de antes. No toca datos.

## Fuera de alcance (a propósito)

- Pagos o cobros dentro de la plataforma.
- Recordatorios automáticos por WhatsApp/SMS/email.
