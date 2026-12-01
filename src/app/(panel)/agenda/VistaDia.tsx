'use client'

import Link from 'next/link'
import { Fragment } from 'react'
import BotonEnviar from '@/componentes/BotonEnviar'
import {
  IconoAgenda,
  IconoAlerta,
  IconoCheck,
  IconoFlechaDerecha,
  IconoNota,
  IconoSede,
  IconoX,
} from '@/componentes/Iconos'
import { ChipEstado, Vacio } from '@/componentes/ui'
import {
  COBERTURAS,
  iniciales,
  tipoSesionDe,
  type TurnoExpandido,
} from '@/lib/dominio'
import { hhmm, minutos, yaPasoRespecto, type Momento } from '@/lib/fechas'
import type { Sesion } from '@/lib/sesion'
import { marcarTurno } from '../turnos/acciones'

interface Props {
  turnos: TurnoExpandido[]
  mostrarProfesional: boolean
  sesion: Sesion
  fecha: string
  /** Hora de pared actual del centro, calculada en el servidor (evita desfasaje de hidratación). */
  ahora: Momento
}

/*
 * Botones de acción rápida: en el celular, al menos 44 px de alto (se tocan
 * con el pulgar entre paciente y paciente) y texto legible; desde sm vuelven
 * al tamaño compacto de antes.
 */
const BOTON_RAPIDO =
  'inline-flex min-h-11 flex-1 items-center justify-center gap-1.5 whitespace-nowrap rounded-lg px-4 py-2 text-sm font-semibold ' +
  'sm:min-h-0 sm:flex-none sm:px-3 sm:py-1.5 sm:text-xs'

/** Separador "Ahora" entre los turnos de hoy (usa el `ahora` del servidor). */
function MarcadorAhora({ hora }: { hora: string }) {
  return (
    <li className="flex items-center gap-2 px-1" aria-label={'Ahora, ' + hora}>
      <span className="size-2.5 shrink-0 rounded-full bg-rose-500" aria-hidden="true" />
      <span className="text-xs font-semibold tabular-nums text-rose-600 dark:text-rose-400" aria-hidden="true">
        Ahora · {hora}
      </span>
      <span className="h-0.5 flex-1 rounded-full bg-rose-500/70" aria-hidden="true" />
    </li>
  )
}

function capitalizar(texto?: string | null) {
  if (!texto) return ''
  return texto
    .toLowerCase()
    .split(' ')
    .map((w) => w.charAt(0).toUpperCase() + w.slice(1))
    .join(' ')
}

export default function VistaDia({
  turnos,
  mostrarProfesional,
  sesion,
  fecha,
  ahora,
}: Props) {
  const usuarioId = sesion.perfil.id
  const puedeCargarTurnos = sesion.puedeCargarTurnos

  if (turnos.length === 0) {
    return (
      <div className="tarjeta-sombra">
        <Vacio
          Icono={IconoAgenda}
          titulo="No hay turnos para este día"
          texto="Los turnos programados para esta fecha se mostrarán aquí ordenados cronológicamente."
          accion={
            puedeCargarTurnos ? (
              <Link
                href={'/turnos/nuevo?fecha=' + fecha}
                className="boton-primario boton-chico"
              >
                Cargar un turno
              </Link>
            ) : undefined
          }
        />
      </div>
    )
  }

  // Dónde va la línea de "ahora": antes del primer turno que todavía no
  // empezó. Solo si la fecha mostrada es hoy.
  const esHoy = fecha === ahora.fecha
  const minAhora = minutos(ahora.hora)
  let indiceAhora = -1
  if (esHoy) {
    indiceAhora = turnos.findIndex((t) => minutos(t.hora_inicio) > minAhora)
    if (indiceAhora === -1) indiceAhora = turnos.length
  }
  const marcador = <MarcadorAhora hora={ahora.hora} />

  return (
    <ul className="space-y-3">
      {turnos.map((t, i) => {
        // Un turno que aparece pero atiende otra es uno que cargué yo para
        // ella: se puede ver y corregir, pero el registro clínico (marcar
        // realizado/ausente, cargar la nota) es solo de quien atiende.
        const propio = t.profesional_id === usuarioId
        const paraOtra = !propio
        const puedeMarcar =
          propio && t.estado !== 'cancelado' && yaPasoRespecto(t.fecha, hhmm(t.hora_inicio), ahora)

        const tipo = tipoSesionDe(t.tipo_sesion)

        const nombrePaciente = t.paciente
          ? `${capitalizar(t.paciente.apellido)}, ${capitalizar(t.paciente.nombre)}`
          : 'Paciente sin datos'

        const avatarIniciales = t.paciente
          ? iniciales(`${t.paciente.nombre} ${t.paciente.apellido}`)
          : '?'

        return (
          <Fragment key={t.id}>
          {i === indiceAhora && marcador}
          <li
            className="tarjeta-sombra group relative flex flex-col gap-4 overflow-hidden p-4 sm:flex-row sm:items-center sm:gap-5 transition-all duration-200 hover:-translate-y-0.5 hover:shadow-md hover:border-marca-300 dark:hover:border-marca-700/60"
          >
            {/* Barra lateral indicadora del tipo de sesión */}
            <div
              className={
                'absolute inset-y-0 left-0 w-1.5 sm:w-2 transition-colors ' +
                (tipo.punto || 'bg-marca-500')
              }
            />

            {/* Bloque horario + Avatar */}
            <div className="flex items-center gap-3 pl-1.5 sm:pl-1">
              {/* Horario en cápsula */}
              <div className="flex flex-col items-center justify-center rounded-xl border border-linea bg-slate-50/90 px-3 py-2 text-center shadow-2xs dark:bg-slate-800/90 min-w-[5.25rem] shrink-0">
                <span className="text-base font-bold tabular-nums tracking-tight text-slate-900 dark:text-white">
                  {hhmm(t.hora_inicio)}
                </span>
                <span className="text-[0.7rem] font-medium tabular-nums text-slate-500 dark:text-slate-400">
                  hasta {hhmm(t.hora_fin)}
                </span>
              </div>

              {/* Avatar con iniciales */}
              <div className="grid size-9.5 shrink-0 place-items-center rounded-full bg-gradient-to-br from-marca-100 to-marca-200 text-xs font-bold text-marca-800 ring-2 ring-white shadow-2xs dark:from-marca-950 dark:to-marca-900 dark:text-marca-300 dark:ring-slate-800">
                {avatarIniciales}
              </div>
            </div>

            {/* Información del paciente y sesión */}
            <div className="min-w-0 flex-1 pl-1.5 sm:pl-0">
              <div className="flex flex-wrap items-baseline gap-x-2.5">
                <Link
                  href={'/pacientes/' + t.paciente_id}
                  className={
                    'text-base font-bold text-slate-900 transition-colors hover:text-marca-600 dark:text-white dark:hover:text-marca-400' +
                    (t.estado === 'cancelado' ? ' line-through decoration-slate-400' : '')
                  }
                >
                  {nombrePaciente}
                </Link>
              </div>

              {/* Etiquetas y chips */}
              <div className="mt-1.5 flex flex-wrap items-center gap-2 text-xs">
                <span className={'chip ' + tipo.chip}>
                  <span className={'size-1.5 rounded-full ' + tipo.punto} />
                  {tipo.etiqueta}
                </span>

                {t.paciente && (
                  <span className="rounded-full border border-slate-200 bg-slate-100/70 px-2.5 py-0.5 font-medium text-slate-600 dark:border-slate-700 dark:bg-slate-800 dark:text-slate-300">
                    {t.paciente.cobertura === 'obra_social'
                      ? (t.paciente.obra_social ?? COBERTURAS.obra_social)
                      : COBERTURAS.particular}
                  </span>
                )}

                {t.paciente?.precauciones && (
                  <span
                    className="chip max-w-full bg-amber-50 text-amber-900 ring-amber-300 dark:bg-amber-950/40 dark:text-amber-300 dark:ring-amber-700"
                    title={t.paciente.precauciones}
                  >
                    <IconoAlerta className="size-3.5 shrink-0" />
                    <span className="truncate">{t.paciente.precauciones}</span>
                  </span>
                )}

                {t.origen === 'online' && (
                  <span className="chip bg-sky-50 text-sky-700 ring-sky-200 dark:bg-sky-950/40 dark:text-sky-300 dark:ring-sky-800">
                    Reserva online
                  </span>
                )}
              </div>

              {/* Metadatos: Profesional y Sede */}
              {paraOtra && t.profesional && (
                <p className="mt-1.5 inline-flex items-center gap-1 rounded-md bg-amber-50 px-2 py-0.5 text-xs font-semibold text-amber-800 ring-1 ring-inset ring-amber-200 dark:bg-amber-950/40 dark:text-amber-300 dark:ring-amber-800/60">
                  Para {t.profesional.nombre}
                </p>
              )}

              {((mostrarProfesional && !paraOtra) || t.sede) && (
                <div className="mt-1.5 flex flex-wrap items-center gap-x-3 text-xs text-slate-400 dark:text-slate-500">
                  {mostrarProfesional && !paraOtra && t.profesional && (
                    <span className="inline-flex items-center gap-1 font-medium text-slate-600 dark:text-slate-300">
                      Kgo. {t.profesional.nombre}
                    </span>
                  )}
                  {t.sede && (
                    <span className="inline-flex items-center gap-1">
                      <IconoSede className="size-3.5 text-slate-400" />
                      {t.sede.nombre}
                    </span>
                  )}
                </div>
              )}
            </div>

            {/* Estado del turno */}
            <div className="shrink-0 pl-1.5 sm:pl-0">
              <ChipEstado estado={t.estado} />
            </div>

            {/* Botones de acción rápida */}
            <div className="flex flex-wrap items-center gap-2 pl-1.5 sm:pl-0 no-imprimir sm:ml-auto">
              {puedeMarcar && t.estado !== 'realizado' && (
                <form action={marcarTurno} className="flex flex-1 sm:flex-none">
                  <input type="hidden" name="turno_id" value={t.id} />
                  <input type="hidden" name="estado" value="realizado" />
                  <BotonEnviar
                    className={BOTON_RAPIDO + ' bg-emerald-600 text-white shadow-2xs transition-all hover:bg-emerald-700 active:scale-95 disabled:opacity-70'}
                    cargando="Guardando…"
                  >
                    <IconoCheck className="size-3.5" />
                    <span>Realizado</span>
                  </BotonEnviar>
                </form>
              )}

              {puedeMarcar && t.estado !== 'ausente' && (
                <form action={marcarTurno} className="flex flex-1 sm:flex-none">
                  <input type="hidden" name="turno_id" value={t.id} />
                  <input type="hidden" name="estado" value="ausente" />
                  <BotonEnviar
                    className={BOTON_RAPIDO + ' border border-slate-300 bg-white text-slate-700 shadow-2xs transition-all hover:border-rose-200 hover:bg-rose-50 hover:text-rose-700 active:scale-95 disabled:opacity-70 dark:border-slate-700 dark:bg-slate-800 dark:text-slate-200 dark:hover:bg-rose-950/40 dark:hover:text-rose-300'}
                    cargando="Guardando…"
                  >
                    <IconoX className="size-3.5" />
                    <span>Ausente</span>
                  </BotonEnviar>
                </form>
              )}

              {t.estado === 'realizado' && propio && (
                <Link
                  href={'/turnos/' + t.id + '#observacion'}
                  className={
                    BOTON_RAPIDO + ' transition-all ' +
                    (t.tiene_observacion
                      ? 'border border-slate-300 bg-white text-slate-700 hover:bg-slate-50 dark:border-slate-700 dark:bg-slate-800 dark:text-slate-200'
                      : 'bg-marca-600 text-white shadow-2xs hover:bg-marca-700')
                  }
                >
                  <IconoNota className="size-3.5" />
                  <span>{t.tiene_observacion ? 'Ver nota' : 'Cargar nota'}</span>
                </Link>
              )}

              <Link
                href={'/turnos/' + t.id}
                className="inline-flex min-h-11 flex-1 items-center justify-center gap-1 rounded-lg border border-transparent px-3 py-2 text-sm font-semibold text-slate-600 sm:min-h-0 sm:flex-none sm:px-2.5 sm:py-1.5 sm:text-xs transition-colors hover:bg-slate-100 hover:text-slate-900 dark:text-slate-400 dark:hover:bg-slate-800 dark:hover:text-slate-200"
              >
                <span>Detalle</span>
                <IconoFlechaDerecha className="size-3.5" />
              </Link>
            </div>
          </li>
          </Fragment>
        )
      })}
      {indiceAhora === turnos.length && marcador}
    </ul>
  )
}
