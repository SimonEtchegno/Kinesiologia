'use server'

import { revalidatePath } from 'next/cache'
import { altaTurnoIdempotente, esSolape, type PuertoAlta } from '@/lib/altaTurno'
import type { EstadoTurno } from '@/lib/dominio'
import { desdeMinutos, esHora, esISO, hhmm, minutos, yaPaso } from '@/lib/fechas'
import {
  capacidadDisponible,
  estaEnHorarioDeAtencion,
  observacionDeTurno,
  turnoPorId,
  type Cliente,
} from '@/lib/datos'
import { exigirSesion } from '@/lib/sesion'
import { clienteServidor } from '@/lib/supabase/servidor'
import { esUuid, nuevoUuid } from '@/lib/uuid'

export interface Resultado {
  error?: string
  ok?: string
  id?: string
}

/**
 * Corregir un turno (reprogramar, cancelar, cambiarle el tipo) lo puede
 * hacer quien lo atiende y también quien lo cargó, para poder deshacer su
 * propio error al cargárselo a una colega. Marcar realizado/ausente y la
 * nota clínica NO: eso es registro clínico de quien atendió.
 */
function puedeCorregir(
  turno: { profesional_id: string; created_by: string | null },
  perfilId: string,
): boolean {
  return turno.profesional_id === perfilId || turno.created_by === perfilId
}

async function agregarEvento(
  supabase: Cliente,
  centroId: string,
  turnoId: string,
  tipo: string,
  detalle: string | null,
  usuarioId: string,
) {
  await supabase
    .from('turno_eventos')
    .insert({ centro_id: centroId, turno_id: turnoId, tipo, detalle, usuario_id: usuarioId })
}

// ============================================================
// UC-03 — Registrar un turno
//
// Idempotente: el formulario manda clave_turno y clave_paciente (UUID
// generados una vez por formulario) y se usan como id de las filas. Si el
// mismo envío llega dos veces, el segundo devuelve lo que creó el primero.
// La lógica está en src/lib/altaTurno.ts; acá solo van las consultas.
// ============================================================
export async function crearTurno(_previo: Resultado, datos: FormData): Promise<Resultado> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  // UC-03: un kinesiólogo puede cargar turnos para cualquier profesional
  // activo del centro, no solo para sí mismo (p. ej. dos kinesiólogas que
  // se cubren la agenda una a la otra).
  if (!sesion.esAdmin && !sesion.centro.kinesiologos_pueden_crear_turnos) {
    return { error: 'En este centro los turnos los carga el administrador.' }
  }

  const profesionalId = String(datos.get('profesional_id') ?? '')
  const fecha = String(datos.get('fecha') ?? '')
  const horaInicio = String(datos.get('hora_inicio') ?? '')
  const duracion = Number(datos.get('duracion') ?? sesion.centro.duracion_turno_min)
  const tipoSesion = String(datos.get('tipo_sesion') ?? '').trim() || 'Kinesiología'
  const sedeId = String(datos.get('sede_id') ?? '') || null
  const forzar = datos.get('forzar_fuera_de_horario') === 'si'
  const pacienteId = String(datos.get('paciente_id') ?? '')

  // Sin claves (p. ej. una pestaña con el JS de antes del deploy): se
  // generan acá. Ese envío no queda protegido contra reintentos, pero
  // funciona igual que antes.
  const claveTurnoForm = datos.get('clave_turno')
  const clavePacienteForm = datos.get('clave_paciente')
  const claveTurno = esUuid(claveTurnoForm) ? claveTurnoForm.toLowerCase() : nuevoUuid()
  const clavePaciente = esUuid(clavePacienteForm) ? clavePacienteForm.toLowerCase() : nuevoUuid()

  // Datos del paciente que se da de alta en el mismo paso (precondición de UC-03).
  const nuevo = {
    nombre: String(datos.get('nuevo_nombre') ?? '').trim(),
    apellido: String(datos.get('nuevo_apellido') ?? '').trim(),
    telefono: String(datos.get('nuevo_telefono') ?? '').trim() || null,
    cobertura: String(datos.get('nuevo_cobertura') ?? 'particular') as 'particular' | 'obra_social',
    obraSocial: String(datos.get('nuevo_obra_social') ?? '').trim() || null,
    nacimiento: String(datos.get('nuevo_fecha_nacimiento') ?? '').trim() || null,
    diagnostico: String(datos.get('nuevo_diagnostico') ?? '').trim() || null,
    precauciones: String(datos.get('nuevo_precauciones') ?? '').trim() || null,
  }

  const horaFin = esHora(horaInicio) ? desdeMinutos(minutos(horaInicio) + duracion) : ''

  const puerto: PuertoAlta = {
    async turnoCargadoPorMi(id) {
      const { data } = await supabase
        .from('turnos')
        .select('id, profesional_id, paciente_id, fecha, hora_inicio')
        .eq('id', id)
        .eq('created_by', sesion.perfil.id)
        .maybeSingle()
      return data
    },

    async validar() {
      if (!profesionalId) return { error: 'Elegí el profesional que va a atender.', enHorario: false }
      if (!esISO(fecha)) return { error: 'La fecha no es válida.', enHorario: false }
      if (!esHora(horaInicio)) return { error: 'El horario no es válido.', enHorario: false }
      if (yaPaso(fecha, horaInicio, sesion.zonaHoraria)) {
        return { error: 'Ese horario ya pasó. Elegí uno más adelante.', enHorario: false }
      }
      if (!Number.isFinite(duracion) || duracion < 10 || duracion > 240) {
        return { error: 'La duración tiene que estar entre 10 y 240 minutos.', enHorario: false }
      }

      if (pacienteId === '__nuevo') {
        if (!nuevo.nombre || !nuevo.apellido) {
          return { error: 'Para dar de alta al paciente hace falta nombre y apellido.', enHorario: false }
        }
        if (nuevo.cobertura === 'obra_social' && !nuevo.obraSocial) {
          return { error: 'Indicá la obra social del paciente.', enHorario: false }
        }
        if (nuevo.nacimiento && !esISO(nuevo.nacimiento)) {
          return { error: 'La fecha de nacimiento no es válida.', enHorario: false }
        }
      } else if (!pacienteId) {
        return { error: 'Elegí el paciente.', enHorario: false }
      }

      if (minutos(horaFin) > 24 * 60) return { error: 'El turno no puede pasar de la medianoche.', enHorario: false }

      const enHorario = await estaEnHorarioDeAtencion(supabase, profesionalId, fecha, horaInicio, horaFin)
      if (!enHorario && !forzar) {
        return {
          error:
            'Ese horario queda fuera de las franjas de atención del profesional. Elegí otro, o confirmá que querés cargarlo igual.',
          enHorario,
        }
      }

      const capacidad = await capacidadDisponible(supabase, profesionalId, fecha, horaInicio, horaFin, tipoSesion)
      if (!capacidad.disponible) return { error: capacidad.motivo!, enHorario }

      return { enHorario }
    },

    async insertarPaciente(id) {
      const { error } = await supabase.from('pacientes').insert({
        id,
        centro_id: sesion.centro.id,
        created_by: sesion.perfil.id,
        nombre: nuevo.nombre,
        apellido: nuevo.apellido,
        telefono: nuevo.telefono,
        cobertura: nuevo.cobertura,
        obra_social: nuevo.cobertura === 'obra_social' ? nuevo.obraSocial : null,
        fecha_nacimiento: nuevo.nacimiento,
        diagnostico: nuevo.diagnostico,
        precauciones: nuevo.precauciones,
      })
      return { error }
    },

    async pacienteCargadoPorMi(id) {
      const { data } = await supabase
        .from('pacientes')
        .select('nombre, apellido')
        .eq('id', id)
        .eq('created_by', sesion.perfil.id)
        .maybeSingle()
      return data
    },

    async buscarDuplicado(idPaciente) {
      // limit(1) y no maybeSingle(): si ya hubiera dos duplicados,
      // maybeSingle() daba error, se ignoraba y se insertaba un tercero.
      const { data, error } = await supabase
        .from('turnos')
        .select('id')
        .eq('profesional_id', profesionalId)
        .eq('paciente_id', idPaciente)
        .eq('fecha', fecha)
        .eq('hora_inicio', horaInicio + ':00')
        .neq('estado', 'cancelado')
        .limit(1)
      return { id: data?.[0]?.id ?? null, error }
    },

    async insertarTurno(id, idPaciente) {
      const { error } = await supabase.from('turnos').insert({
        id,
        centro_id: sesion.centro.id,
        profesional_id: profesionalId,
        paciente_id: idPaciente,
        sede_id: sedeId,
        fecha,
        hora_inicio: horaInicio + ':00',
        hora_fin: horaFin + ':00',
        tipo_sesion: tipoSesion,
        estado: 'confirmado',
        origen: 'centro',
        created_by: sesion.perfil.id,
      })
      return { error }
    },

    nuevoId: nuevoUuid,
  }

  const r = await altaTurnoIdempotente(puerto, {
    claveTurno,
    clavePaciente,
    profesionalId,
    pacienteId,
    fecha,
    horaInicio,
    nuevoPaciente: pacienteId === '__nuevo' ? { nombre: nuevo.nombre, apellido: nuevo.apellido } : undefined,
  })
  if (!r.ok) return { error: r.error }

  // La bitácora, una sola vez: solo el envío que de verdad insertó.
  if (r.creado) {
    await agregarEvento(
      supabase,
      sesion.centro.id,
      r.id,
      'creado',
      fecha + ' ' + horaInicio + '–' + horaFin + (r.enHorario ? '' : ' (fuera de horario)'),
      sesion.perfil.id,
    )
  }

  // También en el camino idempotente: si la respuesta del primer envío se
  // perdió, el navegador nunca se enteró de que la agenda cambió.
  revalidatePath('/agenda')
  return { ok: 'Turno creado.', id: r.id }
}


// ============================================================
// UC-04 — Reprogramar
// ============================================================
export async function reprogramarTurno(_previo: Resultado, datos: FormData): Promise<Resultado> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  const turnoId = String(datos.get('turno_id') ?? '')
  const fecha = String(datos.get('fecha') ?? '')
  const horaInicio = String(datos.get('hora_inicio') ?? '')
  const forzar = datos.get('forzar_fuera_de_horario') === 'si'

  if (!esISO(fecha) || !esHora(horaInicio)) return { error: 'Revisá la fecha y el horario.' }
  if (yaPaso(fecha, horaInicio, sesion.zonaHoraria)) return { error: 'Ese horario ya pasó. Elegí uno más adelante.' }

  const turno = await turnoPorId(supabase, turnoId)
  if (!turno) return { error: 'No encontramos el turno.' }
  if (['realizado', 'ausente', 'cancelado'].includes(turno.estado)) {
    return { error: 'Este turno ya está cerrado: no se puede reprogramar.' }
  }
  if (!puedeCorregir(turno, sesion.perfil.id)) {
    return { error: 'Ese turno lo atiende otra profesional: solo ella puede modificarlo.' }
  }

  const duracion = minutos(turno.hora_fin) - minutos(turno.hora_inicio)
  const horaFin = desdeMinutos(minutos(horaInicio) + duracion)
  if (fecha === turno.fecha && horaInicio === turno.hora_inicio.slice(0, 5)) {
    return { error: 'Es el mismo horario que ya tenía.' }
  }

  const enHorario = await estaEnHorarioDeAtencion(supabase, turno.profesional_id, fecha, horaInicio, horaFin)
  if (!enHorario && !forzar) {
    return {
      error:
        'Ese horario queda fuera de las franjas de atención del profesional. Elegí otro, o confirmá que querés reprogramarlo igual.',
    }
  }

  const capacidad = await capacidadDisponible(
    supabase, turno.profesional_id, fecha, horaInicio, horaFin, turno.tipo_sesion, turno.id,
  )
  if (!capacidad.disponible) {
    return { error: capacidad.motivo! }
  }

  const { error } = await supabase
    .from('turnos')
    .update({
      fecha,
      hora_inicio: horaInicio + ':00',
      hora_fin: horaFin + ':00',
      estado: 'reprogramado',
    })
    .eq('id', turno.id)

  if (error) {
    if (esSolape(error)) return { error: 'Ese horario ya está ocupado.' }
    return { error: error.message }
  }

  await agregarEvento(
    supabase,
    sesion.centro.id,
    turno.id,
    'reprogramado',
    'A ' + fecha + ' ' + horaInicio + (enHorario ? '' : ' (fuera de horario)'),
    sesion.perfil.id,
  )

  revalidatePath('/agenda')
  revalidatePath('/turnos/' + turno.id)
  return { ok: 'Turno reprogramado.' }
}

// ============================================================
// UC-04 — Cancelar
// ============================================================
export async function cancelarTurno(_previo: Resultado, datos: FormData): Promise<Resultado> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  const turnoId = String(datos.get('turno_id') ?? '')
  const motivo = String(datos.get('motivo') ?? '').trim()

  const turno = await turnoPorId(supabase, turnoId)
  if (!turno) return { error: 'No encontramos el turno.' }
  if (['realizado', 'ausente', 'cancelado'].includes(turno.estado)) {
    return { error: 'Este turno ya está cerrado: no se puede cancelar.' }
  }
  if (!puedeCorregir(turno, sesion.perfil.id)) {
    return { error: 'Ese turno lo atiende otra profesional: solo ella puede cancelarlo.' }
  }

  const { error } = await supabase
    .from('turnos')
    .update({ estado: 'cancelado', motivo: motivo || null })
    .eq('id', turno.id)
  if (error) return { error: error.message }

  await agregarEvento(supabase, sesion.centro.id, turno.id, 'cancelado', motivo || null, sesion.perfil.id)

  revalidatePath('/agenda')
  revalidatePath('/turnos/' + turno.id)
  return { ok: 'Turno cancelado.' }
}

// ============================================================
// Tipo de sesión — corregir el de un turno ya cargado
// ============================================================
export async function cambiarTipoSesion(_previo: Resultado, datos: FormData): Promise<Resultado> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  const turnoId = String(datos.get('turno_id') ?? '')
  const tipoSesion = String(datos.get('tipo_sesion') ?? '').trim()

  const turno = await turnoPorId(supabase, turnoId)
  if (!turno) return { error: 'No encontramos el turno.' }
  if (turno.estado === 'cancelado') return { error: 'El turno está cancelado.' }
  if (!puedeCorregir(turno, sesion.perfil.id)) {
    return { error: 'Ese turno lo atiende otra profesional: solo ella puede modificarlo.' }
  }
  if (!tipoSesion) return { error: 'Elegí un tipo de sesión.' }
  if (tipoSesion === turno.tipo_sesion) return { error: 'Ya es el tipo que tenía.' }

  const { error } = await supabase.from('turnos').update({ tipo_sesion: tipoSesion }).eq('id', turno.id)
  if (error) return { error: error.message }

  await agregarEvento(
    supabase,
    sesion.centro.id,
    turno.id,
    'tipo',
    turno.tipo_sesion + ' → ' + tipoSesion,
    sesion.perfil.id,
  )

  revalidatePath('/agenda')
  revalidatePath('/turnos/' + turno.id)
  return { ok: 'Tipo de sesión actualizado.' }
}

// ============================================================
// UC-05 — Marcar realizado / ausente
// ============================================================
export async function marcarTurno(datos: FormData): Promise<void> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  const turnoId = String(datos.get('turno_id') ?? '')
  const estado = String(datos.get('estado') ?? '') as EstadoTurno
  if (estado !== 'realizado' && estado !== 'ausente') return

  const turno = await turnoPorId(supabase, turnoId)
  if (!turno) return
  if (turno.estado === 'cancelado') return
  // Registro clínico: solo quien atiende, ni siquiera quien lo cargó.
  if (turno.profesional_id !== sesion.perfil.id) return
  if (!yaPaso(turno.fecha, hhmm(turno.hora_inicio), sesion.zonaHoraria)) return

  const { error } = await supabase.from('turnos').update({ estado }).eq('id', turno.id)
  if (error) return

  await agregarEvento(supabase, sesion.centro.id, turno.id, estado, null, sesion.perfil.id)

  revalidatePath('/agenda')
  revalidatePath('/turnos/' + turno.id)
}

// ============================================================
// UC-06 — Observación clínica
// ============================================================
export async function guardarObservacion(_previo: Resultado, datos: FormData): Promise<Resultado> {
  const sesion = await exigirSesion()
  const supabase = await clienteServidor()

  const turnoId = String(datos.get('turno_id') ?? '')
  const evolucion = String(datos.get('evolucion') ?? '').trim()
  const dolorCrudo = String(datos.get('dolor_referido') ?? '')
  const ejercicios = String(datos.get('ejercicios_indicados') ?? '').trim() || null
  const proxima = String(datos.get('proxima_sesion_sugerida') ?? '').trim() || null

  if (!evolucion) return { error: 'Escribí al menos la evolución de la sesión.' }

  const dolor = dolorCrudo === '' ? null : Number(dolorCrudo)
  if (dolor !== null && (!Number.isInteger(dolor) || dolor < 0 || dolor > 10)) {
    return { error: 'El dolor referido va de 0 a 10.' }
  }

  const turno = await turnoPorId(supabase, turnoId)
  if (!turno) return { error: 'No encontramos el turno.' }
  if (turno.estado !== 'realizado') return { error: 'Primero marcá el turno como realizado.' }
  if (turno.profesional_id !== sesion.perfil.id) {
    return { error: 'La observación la carga la profesional que atendió la sesión.' }
  }

  const existente = await observacionDeTurno(supabase, turnoId)

  // Al corregir una nota ya cargada no se le cambia el autor, aunque la
  // edite el admin: profesional_id queda como quedó la primera vez.
  const { error } = existente
    ? await supabase
        .from('observaciones')
        .update({
          evolucion,
          dolor_referido: dolor,
          ejercicios_indicados: ejercicios,
          proxima_sesion_sugerida: proxima,
        })
        .eq('turno_id', turnoId)
    : await supabase.from('observaciones').insert({
        centro_id: sesion.centro.id,
        turno_id: turnoId,
        paciente_id: turno.paciente_id,
        profesional_id: sesion.perfil.id,
        evolucion,
        dolor_referido: dolor,
        ejercicios_indicados: ejercicios,
        proxima_sesion_sugerida: proxima,
      })

  if (error) return { error: error.message }

  await agregarEvento(supabase, sesion.centro.id, turnoId, 'observacion', null, sesion.perfil.id)

  revalidatePath('/turnos/' + turnoId)
  revalidatePath('/pacientes/' + turno.paciente_id)
  return { ok: 'Observación guardada en el historial del paciente.' }
}
