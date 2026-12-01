import Link from 'next/link'
import { asignarCarriles, PX_POR_MIN, posicion } from '@/lib/agenda'
import type { TurnoExpandido } from '@/lib/dominio'
import { desdeISO, desdeMinutos, DIAS_CORTOS, DIAS_SEMANA, type Momento } from '@/lib/fechas'
import ChipTurno from './ChipTurno'
import LineaAhora from './LineaAhora'
import ScrollGrilla from './ScrollGrilla'

interface Props {
  dias: string[]
  turnosPorDia: Map<string, TurnoExpandido[]>
  ventana: { desde: number; hasta: number }
  hoy: string
  /** Hora de pared actual del centro, calculada en el servidor (evita desfasaje de hidratación). */
  ahora: Momento
  /** Zona horaria del centro, para que la línea de "ahora" avance en el navegador. */
  zona: string
  /** Filtros actuales (prof, sede) para que el link a la vista Día los conserve. */
  filtros: Record<string, string>
  mostrarProfesional: boolean
  miId?: string
}

/*
 * Columnas: regla horaria + 7 días.
 * - Celular (< sm): la regla mide 3rem y cada día ocupa un tercio del ancho
 *   visible, así que entran 3 días y se desliza de a un día (scroll-snap).
 * - sm en adelante: igual que antes (mínimo 52rem, la regla 3.5rem).
 */
const COLUMNAS =
  'grid grid-cols-[3rem_repeat(7,minmax(0,1fr))] sm:grid-cols-[3.5rem_repeat(7,minmax(0,1fr))]'

export default function GrillaSemana({
  dias,
  turnosPorDia,
  ventana,
  hoy,
  ahora,
  zona,
  filtros,
  mostrarProfesional,
  miId,
}: Props) {
  const alto = (ventana.hasta - ventana.desde) * PX_POR_MIN
  const horas: number[] = []
  for (let m = ventana.desde; m <= ventana.hasta; m += 60) horas.push(m)

  const hrefDia = (d: string) => {
    const p = new URLSearchParams()
    for (const [k, v] of Object.entries(filtros)) if (v) p.set(k, v)
    p.set('fecha', d)
    return '/agenda?' + p.toString()
  }

  return (
    <div className="tarjeta overflow-hidden">
      <p className="border-b border-linea bg-slate-50/70 px-3 py-1.5 text-xs text-slate-500 sm:hidden dark:bg-slate-800/70 dark:text-slate-400">
        Deslizá para ver el resto de la semana. Tocá un día para verlo en detalle.
      </p>
      {/* Este es el contenedor con scroll (en los dos ejes): el encabezado
          (sticky top) y la regla horaria (sticky left) se pegan a sus bordes. */}
      <ScrollGrilla
        clave={dias[0] ?? ''}
        className="scroll-fino max-h-[calc(100dvh-5rem)] snap-x snap-mandatory scroll-pl-12 overflow-auto overscroll-x-contain sm:snap-none sm:scroll-pl-0 lg:max-h-[calc(100dvh-3rem)] print:max-h-none print:overflow-visible"
      >
        <div className="w-[calc(3rem_+_(100%_-_3rem)_*_7_/_3)] sm:w-auto sm:min-w-[52rem]">
          {/* Encabezado de días */}
          <div className={COLUMNAS + ' sticky top-0 z-30 border-b border-linea bg-slate-50'}>
            <div className="sticky left-0 z-10 bg-slate-50" />
            {dias.map((d) => {
              const fecha = desdeISO(d)
              const esHoy = d === hoy
              return (
                <Link
                  key={d}
                  href={hrefDia(d)}
                  aria-label={
                    'Ver ' + DIAS_SEMANA[fecha.getDay()] + ' ' + fecha.getDate() + ' en la vista Día'
                  }
                  aria-current={esHoy ? 'date' : undefined}
                  className={
                    'group block border-l border-linea px-1 py-2 text-center sm:px-2 sm:py-2.5 ' +
                    (esHoy ? 'bg-marca-50' : '')
                  }
                >
                  <p className="text-[0.7rem] font-semibold uppercase tracking-wider text-slate-400">
                    {DIAS_CORTOS[fecha.getDay()]}
                  </p>
                  <p
                    className={
                      'mt-0.5 text-lg font-semibold tabular-nums underline-offset-4 group-hover:underline ' +
                      (esHoy ? 'text-marca-700' : 'text-slate-800')
                    }
                  >
                    {fecha.getDate()}
                  </p>
                </Link>
              )
            })}
          </div>

          {/* Cuerpo */}
          <div className={COLUMNAS}>
            {/* Regla horaria: fija a la izquierda al deslizar en horizontal. */}
            <div data-regla="" className="sticky left-0 z-10 bg-white" style={{ height: alto }}>
              {horas.slice(0, -1).map((m) => (
                <span
                  key={m}
                  className="absolute right-1.5 -translate-y-1/2 text-[0.7rem] font-medium tabular-nums text-slate-400 sm:right-2"
                  style={{ top: Math.max((m - ventana.desde) * PX_POR_MIN, 8) }}
                >
                  {desdeMinutos(m)}
                </span>
              ))}
            </div>

            {dias.map((d, i) => {
              const colocados = asignarCarriles(turnosPorDia.get(d) ?? [])
              const esHoy = d === hoy
              return (
                <div
                  key={d}
                  data-hoy={esHoy ? '' : undefined}
                  className="relative snap-start border-l border-linea"
                  style={{
                    height: alto,
                    backgroundImage:
                      'repeating-linear-gradient(to bottom, var(--color-linea) 0 1px, transparent 1px ' +
                      60 * PX_POR_MIN +
                      'px)',
                  }}
                >
                  {colocados.map(({ turno, carril, carriles }) => {
                    const { top, alto: altoTurno } = posicion(turno, ventana.desde)
                    const ancho = 100 / carriles
                    return (
                      <div
                        key={turno.id}
                        className="absolute px-0.5"
                        style={{
                          top,
                          height: altoTurno,
                          left: carril * ancho + '%',
                          width: ancho + '%',
                        }}
                      >
                        <ChipTurno
                          turno={turno}
                          alto={altoTurno}
                          mostrarProfesional={mostrarProfesional}
                          miId={miId}
                          tooltipDerecha={i >= dias.length - 2}
                          tooltipArriba={top + altoTurno > alto - 96}
                        />
                      </div>
                    )
                  })}

                  {esHoy && (
                    <LineaAhora
                      inicial={ahora}
                      zona={zona}
                      fecha={d}
                      desde={ventana.desde}
                      hasta={ventana.hasta}
                    />
                  )}
                </div>
              )
            })}
          </div>
        </div>
      </ScrollGrilla>
    </div>
  )
}
