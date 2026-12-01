'use client'

import { useEffect, useState } from 'react'
import { PX_POR_MIN } from '@/lib/agenda'
import { ahoraEnZona, minutos, type Momento } from '@/lib/fechas'

interface Props {
  /** "Ahora" calculado en el servidor: el primer render usa este valor tal cual (sin desfasaje de hidratación). */
  inicial: Momento
  /** Zona del centro, para ir actualizando la línea en el navegador después de montar. */
  zona: string
  /** Fecha (YYYY-MM-DD) de la columna donde se dibuja. */
  fecha: string
  desde: number
  hasta: number
}

/**
 * Línea roja de "ahora" sobre la columna del día de hoy en la grilla semanal.
 * Arranca con la hora del servidor y, ya montada, se mueve sola cada minuto.
 * Si la hora queda fuera de la ventana de la grilla (o cambia el día), no se dibuja.
 */
export default function LineaAhora({ inicial, zona, fecha, desde, hasta }: Props) {
  const [ahora, setAhora] = useState(inicial)

  useEffect(() => {
    const id = window.setInterval(() => setAhora(ahoraEnZona(zona)), 60_000)
    return () => window.clearInterval(id)
  }, [zona])

  if (ahora.fecha !== fecha) return null
  const m = minutos(ahora.hora)
  if (m < desde || m > hasta) return null

  return (
    <div
      data-ahora=""
      aria-hidden="true"
      className="pointer-events-none absolute inset-x-0 z-[5] h-0.5 -translate-y-1/2 bg-rose-500"
      style={{ top: (m - desde) * PX_POR_MIN }}
    >
      <span className="absolute top-1/2 -left-1 size-2.5 -translate-y-1/2 rounded-full bg-rose-500 ring-2 ring-white dark:ring-slate-900" />
    </div>
  )
}
