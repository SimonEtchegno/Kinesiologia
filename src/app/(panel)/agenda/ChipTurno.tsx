import Link from 'next/link'
import { IconoAlerta } from '@/componentes/Iconos'
import { MarcaEstado } from '@/componentes/ui'
import { ESTADOS, nombreCompleto, tipoSesionDe, type TurnoExpandido } from '@/lib/dominio'
import { hhmm } from '@/lib/fechas'

/**
 * Bloque compacto de la grilla semanal.
 * El color (relleno y barra de la izquierda) dice **qué tipo de sesión** es
 * (ingreso, traumatología, respiratoria…). El **estado** no depende del
 * color, se reconoce por la forma:
 * - confirmado: sin marca (es el estado normal);
 * - realizado ✓, ausente ✕, reprogramado (reloj): marca redonda arriba a la derecha;
 * - cancelado: bloque atenuado y rayado, barra gris, nombre tachado y círculo tachado.
 *
 * El contenido se adapta al alto disponible para que nunca quede texto
 * cortado a la mitad:
 * - muy corto (< 34 px): una sola línea con hora y paciente;
 * - corto (< 50 px): hora + paciente arriba, tipo de sesión abajo;
 * - normal: hora, paciente y tipo en tres líneas.
 */
export default function ChipTurno({
  turno,
  alto,
  mostrarProfesional,
  miId,
  tooltipDerecha = false,
  tooltipArriba = false,
}: {
  turno: TurnoExpandido
  /** Alto en px del bloque, para elegir cuánta información entra. */
  alto: number
  mostrarProfesional?: boolean
  /** Para marcar los turnos que aparecen pero atiende otra profesional. */
  miId?: string
  /** Alinear el detalle al borde derecho del chip (últimas columnas), para que no se salga de la grilla. */
  tooltipDerecha?: boolean
  /** Mostrar el detalle arriba del chip (turnos al final del día), por el mismo motivo. */
  tooltipArriba?: boolean
}) {
  const tipo = tipoSesionDe(turno.tipo_sesion)
  const estado = ESTADOS[turno.estado]
  const cancelado = turno.estado === 'cancelado'
  // Aparece en mi agenda pero lo atiende otra: lo cargué yo para ella.
  const paraOtra = !!miId && turno.profesional_id !== miId
  const nombreProf = turno.profesional?.nombre
  const paciente = nombreCompleto(turno.paciente)
  const precauciones = turno.paciente?.precauciones?.trim() || null

  const titulo =
    hhmm(turno.hora_inicio) +
    '–' +
    hhmm(turno.hora_fin) +
    ' · ' +
    paciente +
    ' · ' +
    tipo.etiqueta +
    ' · ' +
    estado.etiqueta +
    (paraOtra && nombreProf ? ' · para ' + nombreProf : '') +
    (precauciones ? ' · ⚠ ' + precauciones : '')

  const subtitulo =
    paraOtra && nombreProf
      ? 'Para ' + nombreProf
      : tipo.corto + (mostrarProfesional && nombreProf ? ' · ' + nombreProf : '')

  // id estable (sale del turno, no de useId): este componente se renderiza en el servidor.
  const idDetalle = 'detalle-turno-' + turno.id

  const lineas = alto < 34 ? 1 : alto < 50 ? 2 : 3

  const hora = (
    <span className="shrink-0 font-semibold tabular-nums opacity-70">{hhmm(turno.hora_inicio)}</span>
  )
  const nombre = (
    <span className="flex min-w-0 items-center gap-1">
      {precauciones && (
        // Con aria-label el ícono deja de ser decorativo (ver Base en Iconos.tsx).
        <IconoAlerta
          className="size-3 shrink-0 text-amber-700 dark:text-amber-300"
          aria-label="Tiene precauciones"
        />
      )}
      <span className={'min-w-0 truncate font-semibold ' + (cancelado ? 'line-through' : '')}>
        {paciente}
      </span>
    </span>
  )
  // Marca del estado (null si está confirmado).
  const punto = <MarcaEstado estado={turno.estado} />
  const linea2 = <span className="truncate opacity-70">{subtitulo}</span>

  return (
    <div className="group/turno relative h-full">
      <Link
        href={'/turnos/' + turno.id}
        className={
          'flex h-full flex-col gap-px overflow-hidden rounded-md border-l-[3px] px-2 ' +
          'text-[0.7rem] leading-[1.2] ring-1 ring-inset transition-shadow hover:shadow-md ' +
          (lineas === 3 ? 'justify-start py-1.5 ' : 'justify-center py-0.5 ') +
          tipo.chip +
          ' ' +
          (cancelado ? 'border-l-slate-400 opacity-70' : tipo.borde)
        }
        style={
          cancelado
            ? {
                backgroundImage:
                  'repeating-linear-gradient(135deg, transparent 0 5px, rgb(100 116 139 / 0.22) 5px 7px)',
              }
            : undefined
        }
        title={titulo}
        aria-describedby={idDetalle}
      >
        {lineas === 3 ? (
          <>
            <span className="flex items-center gap-1.5">
              {hora}
              <span className="ml-auto">{punto}</span>
            </span>
            {nombre}
            {linea2}
          </>
        ) : (
          <>
            <span className="flex min-w-0 items-center gap-1.5">
              {hora}
              {nombre}
              <span className="ml-auto">{punto}</span>
            </span>
            {lineas === 2 && linea2}
          </>
        )}
      </Link>

      {/* Ese chip puede quedar angosto (hasta 4 turnos comparten el mismo
          horario): este popup muestra el detalle completo al pasar el cursor
          o al llegar con el teclado (foco visible), sin depender del tooltip
          nativo del navegador. En pantallas táctiles no aparece con el toque
          (hover: de Tailwind v4 solo aplica con puntero que puede "flotar") y
          nunca captura toques: el chip sigue siendo un link al turno. */}
      <div
        id={idDetalle}
        role="tooltip"
        className={
          'pointer-events-none invisible absolute z-20 w-max max-w-[16rem] ' +
          (tooltipArriba ? 'bottom-full mb-1.5 ' : 'top-full mt-1.5 ') +
          (tooltipDerecha ? 'right-0 ' : 'left-1/2 -translate-x-1/2 ') +
          'rounded-lg bg-slate-900 px-2.5 py-1.5 text-xs font-medium text-white opacity-0 shadow-lg ring-1 ring-white/10 transition-[opacity,visibility] delay-150 group-hover/turno:visible group-hover/turno:opacity-100 group-has-[a:focus-visible]/turno:visible group-has-[a:focus-visible]/turno:opacity-100 group-has-[a:focus-visible]/turno:delay-0'
        }
      >
        <p className="font-semibold whitespace-nowrap">{paciente}</p>
        {paraOtra && nombreProf && (
          <p className="font-semibold text-amber-300">Lo atiende {nombreProf}</p>
        )}
        <p className="text-white/75">
          {hhmm(turno.hora_inicio)}–{hhmm(turno.hora_fin)} · {tipo.etiqueta} · {estado.etiqueta}
          {!paraOtra && mostrarProfesional && nombreProf ? ' · ' + nombreProf : ''}
        </p>
        {precauciones && (
          <p className="mt-0.5 font-semibold text-amber-300">⚠ {precauciones}</p>
        )}
        <span
          className={
            'absolute border-4 border-transparent ' +
            (tooltipArriba ? 'top-full border-t-slate-900 ' : 'bottom-full border-b-slate-900 ') +
            (tooltipDerecha ? 'right-3' : 'left-1/2 -translate-x-1/2')
          }
        />
      </div>
    </div>
  )
}
