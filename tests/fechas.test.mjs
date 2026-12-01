// Tests de src/lib/fechas.ts (zona horaria del centro) y del escape del CSV.
//
// Sin dependencias nuevas: Node 22 corre el .ts quitándole los tipos.
//   PowerShell:  $env:TZ='UTC'; node --experimental-strip-types --test tests/fechas.test.mjs
//   bash:        TZ=UTC node --experimental-strip-types --test tests/fechas.test.mjs
//
// TZ=UTC simula el servidor de Vercel. Los tests fijan el reloj con
// mock.timers, así que no dependen de la hora en que se corren.

import assert from 'node:assert/strict'
import { afterEach, describe, it, mock } from 'node:test'
import {
  ZONA_POR_DEFECTO,
  ahoraEnZona,
  edad,
  fechaDeTimestamp,
  horaDeTimestamp,
  hoyISO,
  primeroDelMes,
  yaPaso,
  yaPasoRespecto,
  zonaValida,
} from '../src/lib/fechas.ts'
import { celda } from '../src/app/(panel)/reportes/csv/celda.ts'

const procesoEnUTC = new Date().getTimezoneOffset() === 0

function fijarReloj(isoUTC) {
  mock.timers.reset()
  mock.timers.enable({ apis: ['Date'], now: new Date(isoUTC) })
}

afterEach(() => mock.timers.reset())

// Copia de la implementación anterior (hora local del proceso), para
// mostrar que en UTC daba otro resultado.
function hoyISOViejo() {
  const d = new Date()
  return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0')
}
function yaPasoViejo(fecha, hora) {
  const [a, m, d] = fecha.split('-').map(Number)
  const [h, mi] = hora.split(':').map(Number)
  return new Date(a, m - 1, d, h, mi).getTime() <= Date.now()
}

describe('bug reproducido con la implementación vieja (solo con TZ=UTC)', { skip: !procesoEnUTC && 'el proceso no corre en UTC' }, () => {
  it('a las 22:30 en Argentina (01:30 UTC) "hoy" era mañana', () => {
    fijarReloj('2026-12-02T01:30:00Z')
    assert.equal(hoyISOViejo(), '2026-12-02')
    assert.equal(hoyISO(), '2026-12-01')
  })

  it('un turno 2 h en el futuro figuraba como pasado', () => {
    fijarReloj('2026-12-01T13:00:00Z') // 10:00 en Argentina
    assert.equal(yaPasoViejo('2026-12-01', '12:00'), true)
    assert.equal(yaPaso('2026-12-01', '12:00'), false)
  })
})

describe('ahora y hoy en la zona del centro', () => {
  it('hoyISO usa Argentina por defecto aunque el proceso esté en UTC', () => {
    fijarReloj('2026-12-02T01:30:00Z')
    assert.equal(hoyISO(), '2026-12-01')
    assert.deepEqual(ahoraEnZona(), { fecha: '2026-12-01', hora: '22:30' })
  })

  it('cruza la medianoche en Argentina, no en UTC', () => {
    fijarReloj('2026-12-02T03:05:00Z') // 00:05 del 2 en Argentina
    assert.equal(hoyISO(), '2026-12-02')
    assert.deepEqual(ahoraEnZona(), { fecha: '2026-12-02', hora: '00:05' })
    fijarReloj('2026-12-02T02:59:00Z') // 23:59 del 1 en Argentina
    assert.equal(hoyISO(), '2026-12-01')
  })

  it('respeta una zona explícita', () => {
    fijarReloj('2026-12-02T01:30:00Z')
    assert.equal(hoyISO(), '2026-12-01')
    assert.deepEqual(ahoraEnZona('Europe/Madrid'), { fecha: '2026-12-02', hora: '02:30' })
    assert.deepEqual(ahoraEnZona('Asia/Tokyo'), { fecha: '2026-12-02', hora: '10:30' })
    assert.equal(hoyISO('UTC'), '2026-12-02')
  })

  it('una zona inválida o vacía cae en la por defecto', () => {
    assert.equal(zonaValida('No/Existe'), ZONA_POR_DEFECTO)
    assert.equal(zonaValida(''), ZONA_POR_DEFECTO)
    assert.equal(zonaValida(null), ZONA_POR_DEFECTO)
    assert.equal(zonaValida('America/Argentina/Cordoba'), 'America/Argentina/Cordoba')
    fijarReloj('2026-12-02T01:30:00Z')
    assert.equal(hoyISO('No/Existe'), '2026-12-01')
  })

  it('primeroDelMes', () => {
    assert.equal(primeroDelMes('2026-12-31'), '2026-12-01')
  })
})

describe('yaPaso', () => {
  it('se pueden cargar turnos para las próximas horas (crearTurno / slots)', () => {
    fijarReloj('2026-12-01T13:00:00Z') // 10:00 AR
    assert.equal(yaPaso('2026-12-01', '10:30'), false)
    assert.equal(yaPaso('2026-12-01', '12:59'), false)
    assert.equal(yaPaso('2026-12-02', '08:00'), false)
  })

  it('no se puede marcar antes de la hora (marcarTurno)', () => {
    fijarReloj('2026-12-01T13:00:00Z') // 10:00 AR
    assert.equal(yaPaso('2026-12-01', '10:01'), false)
    assert.equal(yaPaso('2026-12-01', '10:00'), true) // llegó la hora
    assert.equal(yaPaso('2026-12-01', '09:59'), true)
    assert.equal(yaPaso('2026-11-30', '23:00'), true)
  })

  it('acepta HH:MM:SS como viene de la base', () => {
    fijarReloj('2026-12-01T13:00:00Z')
    assert.equal(yaPaso('2026-12-01', '09:00:00'), true)
    assert.equal(yaPaso('2026-12-01', '11:00:00'), false)
  })

  it('yaPasoRespecto es pura (para pasar "ahora" del servidor al cliente)', () => {
    const ahora = { fecha: '2026-12-01', hora: '10:00' }
    assert.equal(yaPasoRespecto('2026-12-01', '10:00', ahora), true)
    assert.equal(yaPasoRespecto('2026-12-01', '10:01', ahora), false)
    assert.equal(yaPasoRespecto('2026-11-30', '23:59', ahora), true)
    assert.equal(yaPasoRespecto('2026-12-02', '00:00', ahora), false)
  })
})

describe('timestamps (bitácora)', () => {
  it('created_at se muestra en hora argentina', () => {
    assert.equal(horaDeTimestamp('2026-12-02T02:15:00+00:00'), '23:15')
    assert.equal(fechaDeTimestamp('2026-12-02T02:15:00+00:00'), '2026-12-01')
    assert.equal(horaDeTimestamp('2026-12-01T15:00:00.123456+00:00'), '12:00')
    assert.equal(horaDeTimestamp('2026-12-01T03:00:00Z'), '00:00')
  })
})

describe('edad', () => {
  it('usa el hoy del centro', () => {
    fijarReloj('2026-12-02T01:00:00Z') // 22:00 del 1/12 en AR
    assert.equal(edad('2000-12-02'), 25) // en AR todavía no cumplió
    assert.equal(edad('2000-12-01'), 26)
    assert.equal(edad(null), null)
  })
})

describe('celda (CSV)', () => {
  it('neutraliza fórmulas', () => {
    assert.equal(celda('=HYPERLINK("x")'), '"\'=HYPERLINK(""x"")"')
    assert.equal(celda('+54 11'), "'+54 11")
    assert.equal(celda('-1'), "'-1")
    assert.equal(celda('@SUM(A1)'), "'@SUM(A1)")
    assert.equal(celda('\tx'), "'\tx")
    assert.equal(celda('\rx'), '"\'\rx"')
  })

  it('escapa separador, comillas y saltos', () => {
    assert.equal(celda('a;b'), '"a;b"')
    assert.equal(celda('a\nb'), '"a\nb"')
    assert.equal(celda('a\rb'), '"a\rb"')
    assert.equal(celda('Pérez'), 'Pérez')
    assert.equal(celda(null), '')
    assert.equal(celda(3), '3')
    assert.equal(celda('2026-12-01'), '2026-12-01')
  })
})
