'use client'

import { useEffect, useRef, type ReactNode } from 'react'

/**
 * Contenedor con scroll de la grilla semanal. Es el ancestro con overflow
 * respecto del cual funcionan el encabezado (sticky top) y la columna de
 * horas (sticky left).
 *
 * Después de montar (nunca durante el render) acerca la vista al día de hoy
 * y a la línea de "ahora", si están en la semana visible: en el celular
 * entran ~3 días, así que sin esto hoy podría quedar fuera de pantalla.
 */
export default function ScrollGrilla({
  clave,
  className,
  children,
}: {
  /** Cambia cuando cambia la semana: vuelve a ubicar la vista. */
  clave: string
  className?: string
  children: ReactNode
}) {
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    const el = ref.current
    if (!el) return
    const caja = el.getBoundingClientRect()
    let left = 0
    let top = el.scrollTop

    const hoy = el.querySelector<HTMLElement>('[data-hoy]')
    if (hoy) {
      const regla = el.querySelector<HTMLElement>('[data-regla]')?.offsetWidth ?? 0
      const r = hoy.getBoundingClientRect()
      const visible = r.left >= caja.left + regla - 1 && r.right <= caja.right + 1
      left = visible ? el.scrollLeft : el.scrollLeft + (r.left - caja.left) - regla
    }

    const linea = el.querySelector<HTMLElement>('[data-ahora]')
    if (linea) {
      const r = linea.getBoundingClientRect()
      top = Math.max(0, el.scrollTop + (r.top - caja.top) - el.clientHeight / 3)
    }

    el.scrollTo({ left, top })
  }, [clave])

  return (
    <div ref={ref} className={className}>
      {children}
    </div>
  )
}
