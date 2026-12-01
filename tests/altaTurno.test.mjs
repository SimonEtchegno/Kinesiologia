// Tests de src/lib/altaTurno.ts: alta idempotente de turnos (el bug de
// "al crear un turno se cargan 2 o 3 iguales").
//
// Sin Supabase: una base falsa en memoria implementa PuertoAlta con las
// mismas reglas que importan de la real (clave primaria única, la 0007
// opcional, RLS "solo lo que cargué yo") y con demoras, para poder
// disparar envíos simultáneos.
//   PowerShell:  node --experimental-strip-types --test tests/altaTurno.test.mjs
//   bash:        node --experimental-strip-types --test tests/altaTurno.test.mjs

import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import { altaTurnoIdempotente } from '../src/lib/altaTurno.ts'
import { esUuid, nuevoUuid } from '../src/lib/uuid.ts'

const YO = 'yo'
const espera = (ms) => new Promise((r) => setTimeout(r, ms))

/** Base en memoria. `con0007`: si está la restricción turnos_paciente_sin_solape. */
function baseFalsa({ con0007 = false } = {}) {
  return { turnos: [], pacientes: [], eventos: 0, con0007 }
}

/** PuertoAlta sobre la base falsa, para un envío del formulario. */
function puerto(db, form, { validacion = { enHorario: true } } = {}) {
  const hora = form.horaInicio + ':00'
  return {
    async turnoCargadoPorMi(id) {
      await espera(2)
      return db.turnos.find((t) => t.id === id && t.created_by === YO) ?? null
    },
    async validar() {
      await espera(2)
      return typeof validacion === 'function' ? validacion(db) : validacion
    },
    async insertarPaciente(id) {
      await espera(5)
      if (db.pacientes.some((p) => p.id === id)) return { error: { code: '23505', message: 'pacientes_pkey' } }
      db.pacientes.push({ id, created_by: YO, ...form.nuevoPaciente })
      return { error: null }
    },
    async pacienteCargadoPorMi(id) {
      await espera(2)
      const p = db.pacientes.find((x) => x.id === id && x.created_by === YO)
      return p ? { nombre: p.nombre, apellido: p.apellido } : null
    },
    async buscarDuplicado(pacienteId) {
      await espera(5)
      const t = db.turnos.find(
        (x) => x.profesional_id === form.profesionalId && x.paciente_id === pacienteId &&
          x.fecha === form.fecha && x.hora_inicio === hora && x.estado !== 'cancelado',
      )
      return { id: t?.id ?? null, error: null }
    },
    async insertarTurno(id, pacienteId) {
      await espera(10)
      // Un INSERT es atómico: estas comprobaciones y el push no se intercalan.
      if (db.turnos.some((t) => t.id === id)) return { error: { code: '23505', message: 'turnos_pkey' } }
      if (db.con0007 && db.turnos.some((t) =>
        t.profesional_id === form.profesionalId && t.paciente_id === pacienteId &&
        t.fecha === form.fecha && t.hora_inicio === hora && t.estado !== 'cancelado')) {
        return { error: { code: '23P01', message: 'conflicting key value violates exclusion constraint "turnos_paciente_sin_solape"' } }
      }
      db.turnos.push({
        id, created_by: YO, profesional_id: form.profesionalId, paciente_id: pacienteId,
        fecha: form.fecha, hora_inicio: hora, estado: 'confirmado',
      })
      return { error: null }
    },
    nuevoId: nuevoUuid,
  }
}

/** Lo mismo que hace crearTurno con el resultado: la bitácora solo si insertó. */
async function enviar(db, form, opciones) {
  const r = await altaTurnoIdempotente(puerto(db, form, opciones), form)
  if (r.ok && r.creado) db.eventos++
  return r
}

function formulario(extra = {}) {
  return {
    claveTurno: nuevoUuid(),
    clavePaciente: nuevoUuid(),
    profesionalId: 'prof-1',
    pacienteId: 'pac-1',
    fecha: '2026-12-01',
    horaInicio: '18:00',
    ...extra,
  }
}

const formNuevo = (extra = {}) =>
  formulario({ pacienteId: '__nuevo', nuevoPaciente: { nombre: 'Bbb', apellido: 'Aaa' }, ...extra })

describe('uuid', () => {
  it('nuevoUuid genera UUID válidos y distintos', () => {
    const a = nuevoUuid()
    assert.ok(esUuid(a))
    assert.notEqual(a, nuevoUuid())
  })
  it('esUuid rechaza basura', () => {
    assert.equal(esUuid('x'), false)
    assert.equal(esUuid(null), false)
    assert.equal(esUuid('123e4567-e89b-12d3-a456-42661417400'), false)
    assert.equal(esUuid('123E4567-E89B-12D3-A456-426614174000'), true)
  })
})

describe('paciente existente', () => {
  it('el mismo envío dos veces SIMULTÁNEAS, sin la 0007: un solo turno', async () => {
    const db = baseFalsa()
    const f = formulario()
    const [a, b] = await Promise.all([enviar(db, f), enviar(db, f)])
    assert.equal(db.turnos.length, 1)
    assert.equal(db.eventos, 1, 'la bitácora "creado" se escribe una sola vez')
    assert.ok(a.ok && b.ok)
    assert.equal(a.id, f.claveTurno)
    assert.equal(b.id, f.claveTurno)
  })

  it('tres envíos simultáneos: un solo turno, todos devuelven el mismo id', async () => {
    const db = baseFalsa()
    const f = formulario()
    const rs = await Promise.all([enviar(db, f), enviar(db, f), enviar(db, f)])
    assert.equal(db.turnos.length, 1)
    assert.deepEqual(new Set(rs.map((r) => r.id)), new Set([f.claveTurno]))
  })

  it('reintento posterior: atajo, sin validar de nuevo ni volver a escribir la bitácora', async () => {
    const db = baseFalsa()
    const f = formulario()
    await enviar(db, f)
    // Aunque ahora la validación fallaría (p. ej. el horario ya pasó),
    // el reintento devuelve el turno que ya existe.
    const r = await enviar(db, f, { validacion: { error: 'Ese horario ya pasó.', enHorario: true } })
    assert.deepEqual(r, { ok: true, id: f.claveTurno, creado: false, enHorario: true })
    assert.equal(db.turnos.length, 1)
    assert.equal(db.eventos, 1)
  })

  it('otro formulario (otra clave) con el mismo paciente y hora: devuelve el existente', async () => {
    const db = baseFalsa()
    await enviar(db, formulario())
    const r = await enviar(db, formulario())
    assert.equal(r.ok, true)
    assert.equal(r.creado, false)
    assert.equal(db.turnos.length, 1)
  })

  it('con dos duplicados viejos ya en la base, no se agrega un tercero', async () => {
    const db = baseFalsa()
    for (const id of ['viejo-1', 'viejo-2']) {
      db.turnos.push({ id, created_by: YO, profesional_id: 'prof-1', paciente_id: 'pac-1',
        fecha: '2026-12-01', hora_inicio: '18:00:00', estado: 'confirmado' })
    }
    const r = await enviar(db, formulario())
    assert.equal(r.ok, true)
    assert.equal(db.turnos.length, 2)
  })

  it('error de validación: no inserta nada', async () => {
    const db = baseFalsa()
    const r = await enviar(db, formulario(), { validacion: { error: 'Ese horario ya está completo.', enHorario: true } })
    assert.deepEqual(r, { ok: false, error: 'Ese horario ya está completo.' })
    assert.equal(db.turnos.length, 0)
  })

  it('validación que falla porque el gemelo ya ocupó el lugar: devuelve el del gemelo', async () => {
    const db = baseFalsa()
    const f = formulario()
    await enviar(db, f)
    // Simula que el gemelo terminó entre el atajo y la validación.
    const p = puerto(db, f, { validacion: { error: 'Ese horario ya está completo.', enHorario: true } })
    const turnoCargadoPorMi = p.turnoCargadoPorMi
    let llamadas = 0
    p.turnoCargadoPorMi = async (id) => (++llamadas === 1 ? null : turnoCargadoPorMi(id))
    const r = await altaTurnoIdempotente(p, f)
    assert.deepEqual(r, { ok: true, id: f.claveTurno, creado: false, enHorario: true })
  })

  it('clave reusada para OTRO turno (formulario restaurado de caché): crea uno nuevo, no devuelve el viejo', async () => {
    const db = baseFalsa()
    const f = formulario()
    await enviar(db, f)
    const r = await enviar(db, { ...f, horaInicio: '19:00' })
    assert.equal(r.ok, true)
    assert.equal(r.creado, true)
    assert.notEqual(r.id, f.claveTurno)
    assert.equal(db.turnos.length, 2)
  })

  it('la 0007 frena un duplicado de otra clave y se informa bien', async () => {
    const db = baseFalsa({ con0007: true })
    const p = puerto(db, formulario())
    p.buscarDuplicado = async () => ({ id: null, error: null }) // no lo ve (lo cargó otra)
    db.turnos.push({ id: 'de-otra', created_by: 'otra', profesional_id: 'prof-1', paciente_id: 'pac-1',
      fecha: '2026-12-01', hora_inicio: '18:00:00', estado: 'confirmado' })
    const r = await altaTurnoIdempotente(p, formulario())
    assert.deepEqual(r, { ok: false, error: 'Ese paciente ya tiene un turno a esa hora con ese profesional.' })
  })

  it('si falla el control de duplicados, no inserta a ciegas', async () => {
    const db = baseFalsa()
    const p = puerto(db, formulario())
    p.buscarDuplicado = async () => ({ id: null, error: { code: 'PGRST116', message: 'x' } })
    const r = await altaTurnoIdempotente(p, formulario())
    assert.equal(r.ok, false)
    assert.equal(db.turnos.length, 0)
  })
})

describe('paciente nuevo (alta en el mismo paso)', () => {
  it('dos envíos simultáneos: una sola ficha y un solo turno', async () => {
    const db = baseFalsa()
    const f = formNuevo()
    const [a, b] = await Promise.all([enviar(db, f), enviar(db, f)])
    assert.equal(db.pacientes.length, 1)
    assert.equal(db.pacientes[0].id, f.clavePaciente)
    assert.equal(db.turnos.length, 1)
    assert.equal(db.turnos[0].paciente_id, f.clavePaciente)
    assert.equal(db.eventos, 1)
    assert.equal(a.id, b.id)
  })

  it('reintento posterior: misma ficha, mismo turno', async () => {
    const db = baseFalsa()
    const f = formNuevo()
    await enviar(db, f)
    await enviar(db, f)
    assert.equal(db.pacientes.length, 1)
    assert.equal(db.turnos.length, 1)
  })

  it('si la validación falla no queda una ficha suelta', async () => {
    const db = baseFalsa()
    const r = await enviar(db, formNuevo(), { validacion: { error: 'Fuera de horario.', enHorario: false } })
    assert.equal(r.ok, false)
    assert.equal(db.pacientes.length, 0)
  })

  it('ficha creada y turno fallido: al reintentar con otra hora reusa la ficha', async () => {
    const db = baseFalsa()
    const f = formNuevo()
    // Primer intento: la ficha se crea pero el insert del turno falla.
    const p = puerto(db, f)
    p.insertarTurno = async () => ({ error: { code: '23P01', message: 'Ese horario ya está completo.' } })
    const r1 = await altaTurnoIdempotente(p, f)
    assert.equal(r1.ok, false)
    assert.equal(db.pacientes.length, 1)
    // Segundo intento, mismo formulario (mismas claves), otra hora.
    const r2 = await enviar(db, { ...f, horaInicio: '19:00' })
    assert.equal(r2.ok, true)
    assert.equal(db.pacientes.length, 1)
    assert.equal(db.turnos[0].paciente_id, f.clavePaciente)
  })

  it('clave de paciente reusada para otra persona: ficha nueva, no pisa la anterior', async () => {
    const db = baseFalsa()
    const f = formNuevo()
    await enviar(db, f)
    const r = await enviar(db, formNuevo({
      clavePaciente: f.clavePaciente,
      nuevoPaciente: { nombre: 'Otro', apellido: 'Paciente' },
    }))
    assert.equal(r.ok, true)
    assert.equal(db.pacientes.length, 2)
    assert.notEqual(db.turnos[1].paciente_id, f.clavePaciente)
  })
})
