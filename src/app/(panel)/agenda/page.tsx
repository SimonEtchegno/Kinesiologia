import type { Metadata } from 'next'
import { Encabezado } from '@/componentes/ui'
import { ventanaHoraria } from '@/lib/agenda'
import { horariosDelCentro, listarProfesionales, listarSedes, turnosEnRango } from '@/lib/datos'
import { ahoraEnZona, esISO, semanaDe } from '@/lib/fechas'
import { exigirSesion } from '@/lib/sesion'
import { clienteServidor } from '@/lib/supabase/servidor'
import BarraAgenda, { type Vista } from './BarraAgenda'
import GrillaSemana from './GrillaSemana'
import LeyendaTipos from './LeyendaTipos'
import VistaDia from './VistaDia'

export const metadata: Metadata = {
  title: 'Agenda',
}

interface Parametros {
  fecha?: string
  vista?: string
  prof?: string
  sede?: string
}

export default async function PaginaAgenda({
  searchParams,
}: {
  searchParams: Promise<Parametros>
}) {
  const sesion = await exigirSesion()
  const sp = await searchParams

  // "Ahora" en la zona del centro, calculado una sola vez acá y pasado como
  // prop a los componentes cliente: así el HTML del servidor y la
  // hidratación en el navegador usan exactamente el mismo valor.
  const ahora = ahoraEnZona(sesion.zonaHoraria)
  const hoy = ahora.fecha
  const fecha = esISO(sp.fecha) ? sp.fecha : hoy
  const vista: Vista = sp.vista === 'semana' ? 'semana' : 'dia'
  // Cada profesional ve solo su propia agenda. No depende de ser admin
  // (admin es autoridad de configuración): con la visibilidad por
  // profesional de 0009, pedir la de otra vuelve vacía de todos modos.
  // Ojo: no se filtra por profesional. RLS ya acota lo legible a "mis
  // turnos + los que cargué para una colega", y filtrar por profesional
  // escondería justamente esos últimos, que son los que puede corregir.
  const prof = sesion.veTodosLosTurnos ? (sp.prof ?? 'todos') : 'mios'
  const sede = sp.sede ?? ''
  const profesionalId = prof === 'todos' || prof === 'mios' ? undefined : prof

  const dias = vista === 'semana' ? semanaDe(fecha) : [fecha]
  const primerDia = dias[0]!
  const ultimoDia = dias[dias.length - 1]!

  const supabase = await clienteServidor()
  const [profesionales, sedes, turnos, horarios] = await Promise.all([
    listarProfesionales(supabase),
    listarSedes(supabase),
    turnosEnRango(supabase, primerDia, ultimoDia, {
      profesionalId,
      sedeId: sede || undefined,
    }),
    horariosDelCentro(supabase),
  ])

  const turnosPorDia = new Map<string, typeof turnos>()
  for (const d of dias) turnosPorDia.set(d, [])
  for (const t of turnos) turnosPorDia.get(t.fecha)?.push(t)

  const horariosVisibles = profesionalId
    ? horarios.filter((h) => h.profesional_id === profesionalId)
    : horarios
  const ventana = ventanaHoraria(horariosVisibles, turnos)

  // En la vista "todos" (solo para quien ve todo el centro) cada turno
  // lleva el nombre del profesional. En la vista propia no hace falta:
  // los turnos ajenos que aparecen se marcan solos con "Para X".
  const mostrarProfesional = prof === 'todos' && profesionales.length > 1
  const nombreProf =
    profesionalId && profesionalId !== sesion.perfil.id
      ? profesionales.find((p) => p.id === profesionalId)?.nombre
      : undefined

  const contar = (estado: string) => turnos.filter((t) => t.estado === estado).length

  return (
    <>
      <Encabezado
        titulo={prof === 'todos' ? 'Agenda del centro' : 'Agenda'}
        descripcion={
          nombreProf
            ? 'Turnos de ' + nombreProf
            : prof === 'todos'
              ? 'Todos los profesionales del centro'
              : 'Tus turnos'
        }
      />

      <BarraAgenda
        fecha={fecha}
        hoy={hoy}
        vista={vista}
        prof={prof}
        sede={sede}
        profesionales={profesionales}
        sedes={sedes}
        puedeElegirProfesional={sesion.veTodosLosTurnos}
        puedeCargarTurnos={sesion.puedeCargarTurnos}
      />

      {turnos.length > 0 && (
        <div className="mb-5 flex flex-wrap items-center gap-2 sm:gap-3 text-xs">
          <div className="inline-flex items-center gap-2 rounded-xl border border-linea bg-white px-3 py-1.5 shadow-2xs dark:border-slate-800">
            <span className="size-2 rounded-full bg-slate-400" />
            <span className="text-slate-500 dark:text-slate-400">Total:</span>
            <span className="font-bold text-slate-900 dark:text-white tabular-nums">{turnos.length}</span>
          </div>

          <div className="inline-flex items-center gap-2 rounded-xl border border-emerald-200/80 bg-emerald-50/70 px-3 py-1.5 text-emerald-800 shadow-2xs dark:border-emerald-800/60 dark:bg-emerald-950/40 dark:text-emerald-300">
            <span className="size-2 rounded-full bg-emerald-500" />
            <span>Realizados:</span>
            <span className="font-bold tabular-nums">{contar('realizado')}</span>
          </div>

          <div className="inline-flex items-center gap-2 rounded-xl border border-marca-200/80 bg-marca-50/70 px-3 py-1.5 text-marca-800 shadow-2xs dark:border-marca-800/60 dark:bg-marca-950/40 dark:text-marca-300">
            <span className="size-2 rounded-full bg-marca-500" />
            <span>Pendientes:</span>
            <span className="font-bold tabular-nums">{contar('confirmado') + contar('reprogramado')}</span>
          </div>

          <div className="inline-flex items-center gap-2 rounded-xl border border-rose-200/80 bg-rose-50/70 px-3 py-1.5 text-rose-800 shadow-2xs dark:border-rose-800/60 dark:bg-rose-950/40 dark:text-rose-300">
            <span className="size-2 rounded-full bg-rose-500" />
            <span>Ausentes:</span>
            <span className="font-bold tabular-nums">{contar('ausente')}</span>
          </div>
        </div>
      )}

      {vista === 'semana' ? (
        <GrillaSemana
          dias={dias}
          turnosPorDia={turnosPorDia}
          ventana={ventana}
          hoy={hoy}
          ahora={ahora}
          zona={sesion.zonaHoraria}
          filtros={{ prof: sp.prof ?? '', sede: sp.sede ?? '' }}
          mostrarProfesional={mostrarProfesional}
          miId={sesion.perfil.id}
        />
      ) : (
        <VistaDia
          turnos={turnosPorDia.get(fecha) ?? []}
          mostrarProfesional={mostrarProfesional}
          sesion={sesion}
          fecha={fecha}
          ahora={ahora}
        />
      )}

      <LeyendaTipos turnos={turnos} />
    </>
  )
}
