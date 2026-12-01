'use client'

import { useEffect, useSyncExternalStore } from 'react'
import { IconoLuna, IconoSol } from '@/componentes/Iconos'

// El tema vive en localStorage (+ preferencia del sistema): lo leemos como
// "store externo" con useSyncExternalStore en vez de copiarlo a un estado en
// un effect. En el servidor (y en la hidratación) vale null → placeholder.
const oyentes = new Set<() => void>()

function suscribir(oyente: () => void) {
  oyentes.add(oyente)
  return () => {
    oyentes.delete(oyente)
  }
}

// Lo que eligió el usuario en esta pestaña (por si localStorage no anda).
let eleccion: boolean | null = null

function leerOscuro(): boolean {
  if (eleccion !== null) return eleccion
  let temaGuardado: string | null = null
  try {
    temaGuardado = localStorage.getItem('tema')
  } catch {
    // Sin acceso a localStorage: seguimos la preferencia del sistema.
  }
  const prefiereOscuro = window.matchMedia('(prefers-color-scheme: dark)').matches
  return temaGuardado === 'dark' || (!temaGuardado && prefiereOscuro)
}

function enServidor(): null {
  return null
}

function aplicarClase(oscuro: boolean) {
  if (oscuro) {
    document.documentElement.classList.add('dark')
  } else {
    document.documentElement.classList.remove('dark')
  }
}

export default function BotonTema({ compacto = false }: { compacto?: boolean }) {
  const esOscuro = useSyncExternalStore<boolean | null>(suscribir, leerOscuro, enServidor)

  // Sincroniza la clase del <html> con el tema leído (no toca estado de React).
  useEffect(() => {
    if (esOscuro !== null) aplicarClase(esOscuro)
  }, [esOscuro])

  function alternar() {
    const nuevo = !esOscuro
    eleccion = nuevo
    aplicarClase(nuevo)
    try {
      localStorage.setItem('tema', nuevo ? 'dark' : 'light')
    } catch {
      // Sin localStorage el cambio dura hasta recargar.
    }
    for (const oyente of oyentes) oyente()
  }

  if (esOscuro === null) {
    return <div className={compacto ? 'size-9' : 'h-8 w-full'} aria-hidden="true" />
  }

  if (compacto) {
    return (
      <button
        type="button"
        onClick={alternar}
        className="boton-fantasma boton-chico grid size-9 place-items-center rounded-lg p-0"
        title={esOscuro ? 'Cambiar a modo claro' : 'Cambiar a modo oscuro'}
        aria-label={esOscuro ? 'Cambiar a modo claro' : 'Cambiar a modo oscuro'}
      >
        {esOscuro ? (
          <IconoSol className="size-4 text-amber-400" />
        ) : (
          <IconoLuna className="size-4 text-slate-500" />
        )}
      </button>
    )
  }

  return (
    <button
      type="button"
      onClick={alternar}
      className="boton-fantasma boton-chico w-full justify-start gap-2.5 text-slate-600 hover:text-slate-900"
    >
      {esOscuro ? (
        <>
          <IconoSol className="size-[1.05rem] text-amber-400" />
          <span>Modo claro</span>
        </>
      ) : (
        <>
          <IconoLuna className="size-[1.05rem] text-slate-400" />
          <span>Modo oscuro</span>
        </>
      )}
    </button>
  )
}
