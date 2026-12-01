// ============================================================
// Alta idempotente de un turno (UC-03).
//
// Problema: un mismo "Confirmar turno" podía terminar en 2 o 3 turnos
// iguales (reintento de red, el mismo POST llegando dos veces). El
// control previo "¿ya existe este turno?" no alcanza: dos requests
// simultáneas lo pasan las dos antes de que cualquiera inserte, y con un
// paciente nuevo cada request daba de alta otra ficha.
//
// Solución: el formulario manda dos claves (UUID) generadas una sola vez
// por formulario, y se usan como el id de las filas que se crean:
//   - clave_paciente -> pacientes.id del paciente nuevo
//   - clave_turno    -> turnos.id
// Un segundo envío con las mismas claves choca contra la clave primaria
// (23505), que Postgres resuelve de forma atómica, y en ese caso se
// devuelve lo que ya creó el primero. No hace falta tocar la base.
//
// Sin imports a propósito: la lógica recibe las operaciones de base por
// parámetro (PuertoAlta) para poder probarla sin Supabase
// (tests/altaTurno.test.mjs).
// ============================================================

/** Error tal como lo devuelve PostgREST / Postgres. */
export interface ErrorBase {
  code?: string
  message?: string
}

export interface TurnoExistente {
  id: string
  profesional_id: string
  paciente_id: string
  fecha: string
  hora_inicio: string
}

export interface PedidoAlta {
  /** UUID que será el id del turno. */
  claveTurno: string
  /** UUID que será el id del paciente, si se da de alta en el mismo paso. */
  clavePaciente: string
  profesionalId: string
  /** Id de un paciente existente, o '__nuevo'. */
  pacienteId: string
  fecha: string
  /** 'HH:MM' */
  horaInicio: string
  /** Solo con pacienteId === '__nuevo': para reconocer la ficha propia en un reintento. */
  nuevoPaciente?: { nombre: string; apellido: string }
}

export interface PuertoAlta {
  /** El turno con ese id, solo si lo cargó quien está logueado. */
  turnoCargadoPorMi(id: string): Promise<TurnoExistente | null>
  /** Validaciones del pedido (campos, horario de atención, capacidad). */
  validar(): Promise<{ error?: string; enHorario: boolean }>
  insertarPaciente(id: string): Promise<{ error: ErrorBase | null }>
  /** La ficha con ese id, solo si la cargó quien está logueado. */
  pacienteCargadoPorMi(id: string): Promise<{ nombre: string; apellido: string } | null>
  /** ¿Ya hay un turno vigente de ese paciente, mismo profesional, fecha y hora? */
  buscarDuplicado(pacienteId: string): Promise<{ id: string | null; error: ErrorBase | null }>
  insertarTurno(id: string, pacienteId: string): Promise<{ error: ErrorBase | null }>
  nuevoId(): string
}

export type ResultadoAlta =
  | {
      ok: true
      id: string
      /** true solo si ESTA llamada insertó el turno (para la bitácora). */
      creado: boolean
      enHorario: boolean
    }
  | { ok: false; error: string }

/** `exclusion_violation` de Postgres: se lo agarró una restricción de solape. */
export function esSolape(error: ErrorBase | null): boolean {
  return error?.code === '23P01'
}

/**
 * El solape es el de turnos_paciente_sin_solape (0007): ese paciente ya
 * tiene un turno a esa hora con ese profesional. Puede llegar acá aunque
 * el chequeo previo no lo haya visto, si el turno lo cargó otra persona:
 * con la visibilidad por profesional (0009) no es legible desde acá.
 */
export function esDuplicadoDePaciente(error: ErrorBase | null): boolean {
  return esSolape(error) && (error?.message ?? '').includes('turnos_paciente_sin_solape')
}

/** `unique_violation`: en un insert con id explícito, ese id ya existe. */
function esIdRepetido(error: ErrorBase | null): boolean {
  return error?.code === '23505'
}

/** ¿El turno existente es este mismo pedido (y no otro que reusó la clave)? */
function esElMismoPedido(t: TurnoExistente, p: PedidoAlta): boolean {
  return (
    t.profesional_id === p.profesionalId &&
    t.fecha === p.fecha &&
    t.hora_inicio.slice(0, 5) === p.horaInicio &&
    // Con paciente nuevo el id lo pone la clave, no el formulario.
    (p.pacienteId === '__nuevo' || t.paciente_id === p.pacienteId)
  )
}

function mismoNombre(
  a: { nombre: string; apellido: string },
  b: { nombre: string; apellido: string } | undefined,
): boolean {
  const norm = (s: string) => s.trim().toLowerCase()
  return !!b && norm(a.nombre) === norm(b.nombre) && norm(a.apellido) === norm(b.apellido)
}

function mensajeDeError(error: ErrorBase): string {
  if (esDuplicadoDePaciente(error)) return 'Ese paciente ya tiene un turno a esa hora con ese profesional.'
  if (esSolape(error)) return 'Ese horario ya está ocupado. Elegí otro horario.'
  if (esIdRepetido(error)) return 'No se pudo crear el turno. Probá de nuevo.'
  return error.message ?? 'No se pudo crear el turno.'
}

export async function altaTurnoIdempotente(
  puerto: PuertoAlta,
  pedido: PedidoAlta,
): Promise<ResultadoAlta> {
  let claveTurno = pedido.claveTurno

  // Un envío gemelo (mismas claves) ya terminó: devolver ese turno.
  const yaCreado = async (): Promise<ResultadoAlta | null> => {
    const t = await puerto.turnoCargadoPorMi(claveTurno)
    return t && esElMismoPedido(t, pedido) ? { ok: true, id: t.id, creado: false, enHorario: true } : null
  }

  // 1) Atajo idempotente, antes que cualquier validación: si este mismo
  //    formulario ya creó el turno, la respuesta es ese turno (aunque,
  //    por ejemplo, el horario ya haya pasado mientras tanto).
  const previo = await puerto.turnoCargadoPorMi(claveTurno)
  if (previo) {
    if (esElMismoPedido(previo, pedido)) return { ok: true, id: previo.id, creado: false, enHorario: true }
    // La clave ya se usó para OTRO turno (formulario restaurado de la
    // caché del navegador, por ejemplo): no es un reintento, va una nueva.
    claveTurno = puerto.nuevoId()
  }

  // 2) Validaciones. Van ANTES de dar de alta al paciente, para no dejar
  //    fichas sueltas cuando el turno no se puede cargar.
  const v = await puerto.validar()
  if (v.error) {
    // Si el gemelo terminó mientras validábamos, la validación puede
    // fallar justamente por él (p. ej. "horario completo").
    return (await yaCreado()) ?? { ok: false, error: v.error }
  }

  // 3) Paciente nuevo: su id es la clave. Si ya existe, es la ficha que
  //    creó un envío gemelo: se reutiliza.
  let pacienteId = pedido.pacienteId
  if (pacienteId === '__nuevo') {
    let clavePaciente = pedido.clavePaciente
    let r = await puerto.insertarPaciente(clavePaciente)
    if (esIdRepetido(r.error)) {
      const ficha = await puerto.pacienteCargadoPorMi(clavePaciente)
      if (ficha && mismoNombre(ficha, pedido.nuevoPaciente)) {
        r = { error: null }
      } else {
        // Clave reusada para otra persona: ficha nueva con otra clave.
        clavePaciente = puerto.nuevoId()
        r = await puerto.insertarPaciente(clavePaciente)
      }
    }
    if (r.error) return { ok: false, error: r.error.message ?? 'No se pudo dar de alta al paciente.' }
    pacienteId = clavePaciente
  }

  // 4) Mismo paciente, profesional, fecha y hora ya cargado (por otro
  //    formulario, otra pestaña): se devuelve ese. Si la consulta falla,
  //    no se sigue a ciegas.
  const dup = await puerto.buscarDuplicado(pacienteId)
  if (dup.error) {
    return { ok: false, error: 'No se pudo verificar si el turno ya estaba cargado. Probá de nuevo.' }
  }
  if (dup.id) return { ok: true, id: dup.id, creado: false, enHorario: v.enHorario }

  // 5) Insert con id = clave. Si un gemelo ganó la carrera, este choca
  //    (23505 por la clave primaria, o 23P01 por la 0007) y se devuelve
  //    el del gemelo.
  const ins = await puerto.insertarTurno(claveTurno, pacienteId)
  if (ins.error) {
    return (await yaCreado()) ?? { ok: false, error: mensajeDeError(ins.error) }
  }

  return { ok: true, id: claveTurno, creado: true, enHorario: v.enHorario }
}
