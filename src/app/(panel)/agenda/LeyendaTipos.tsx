import { IconoInfo } from '@/componentes/Iconos'
import { MarcaEstado } from '@/componentes/ui'
import { ESTADOS, tipoSesionDe, type EstadoTurno, type TurnoExpandido } from '@/lib/dominio'

const ESTADOS_LEYENDA: EstadoTurno[] = [
  'confirmado',
  'reprogramado',
  'realizado',
  'ausente',
  'cancelado',
]

const PASTILLA =
  'inline-flex items-center gap-1.5 rounded-lg border border-linea bg-slate-50/80 px-2.5 py-1 text-slate-700 dark:bg-slate-800/80 dark:text-slate-300'

/** Mismo rayado que un turno cancelado en la grilla. */
const RAYADO = {
  backgroundImage:
    'repeating-linear-gradient(135deg, transparent 0 3px, rgb(100 116 139 / 0.35) 3px 5px)',
}

/**
 * Qué significa cada cosa en la agenda: el color es el tipo de sesión (solo
 * lista los tipos que están a la vista) y la marca es el estado del turno.
 */
export default function LeyendaTipos({ turnos }: { turnos: TurnoExpandido[] }) {
  const vistos = new Map<string, ReturnType<typeof tipoSesionDe>>()
  for (const t of turnos) {
    if (!vistos.has(t.tipo_sesion)) vistos.set(t.tipo_sesion, tipoSesionDe(t.tipo_sesion))
  }
  if (vistos.size === 0) return null

  return (
    <div className="tarjeta-sombra mt-7 p-3.5 sm:p-4 text-xs no-imprimir">
      <div className="flex flex-col gap-3.5">
        {/* Tipos de sesión activos: el color del bloque */}
        <div className="flex flex-wrap items-center gap-2">
          <span className="flex items-center gap-1.5 font-bold uppercase tracking-wider text-slate-400 dark:text-slate-500">
            <IconoInfo className="size-3.5" />
            Color = sesión:
          </span>
          {[...vistos.values()].map((tipo) => (
            <span key={tipo.valor} className={PASTILLA}>
              <span
                aria-hidden="true"
                className={
                  'h-3.5 w-5 shrink-0 rounded-sm border-l-[3px] ring-1 ring-inset ' +
                  tipo.chip +
                  ' ' +
                  tipo.borde
                }
              />
              <span className="font-medium">{tipo.etiqueta}</span>
            </span>
          ))}
        </div>

        {/* Estados: la marca del bloque, no un color */}
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-bold uppercase tracking-wider text-slate-400 dark:text-slate-500">
            Marca = estado:
          </span>
          {ESTADOS_LEYENDA.map((e) => (
            <span key={e} className={PASTILLA}>
              {e === 'confirmado' ? (
                <span
                  aria-hidden="true"
                  className="size-4 shrink-0 rounded-full border border-dashed border-slate-400"
                />
              ) : e === 'cancelado' ? (
                <span
                  aria-hidden="true"
                  className="flex h-5 w-7 shrink-0 items-center justify-end rounded-sm border-l-[3px] border-l-slate-400 pr-px ring-1 ring-inset ring-slate-300 dark:ring-slate-600"
                  style={RAYADO}
                >
                  <MarcaEstado estado={e} />
                </span>
              ) : (
                <MarcaEstado estado={e} />
              )}
              <span className={'font-medium ' + (e === 'cancelado' ? 'line-through' : '')}>
                {ESTADOS[e].etiqueta}
              </span>
              {e === 'confirmado' && (
                <span className="text-slate-500 dark:text-slate-400">(sin marca)</span>
              )}
            </span>
          ))}
        </div>
      </div>
    </div>
  )
}
