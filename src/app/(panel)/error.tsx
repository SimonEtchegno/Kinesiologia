'use client' // Los error boundaries tienen que ser Client Components.

import Link from 'next/link'
import { useEffect } from 'react'
import { IconoAlerta } from '@/componentes/Iconos'

/**
 * Error inesperado dentro del panel. El layout (menú) sigue en pantalla:
 * solo se reemplaza el contenido de la página que falló.
 */
export default function ErrorPanel({
  error,
  retry,
}: {
  error: unknown
  retry: () => void
}) {
  useEffect(() => {
    console.error(error)
  }, [error])

  // En producción los errores del servidor llegan sin el mensaje original,
  // solo con un identificador (digest) para buscarlo en los logs.
  const digest =
    error instanceof Error && 'digest' in error && typeof error.digest === 'string'
      ? error.digest
      : null

  return (
    <div className="flex min-h-[50vh] items-center justify-center">
      <div className="tarjeta w-full max-w-md p-7 text-center">
        <span className="mx-auto grid size-12 place-items-center rounded-xl2 bg-rose-50 text-rose-600 dark:bg-rose-500/10 dark:text-rose-300">
          <IconoAlerta className="size-6" />
        </span>
        <h1 className="titulo-pagina mt-4">Algo salió mal</h1>
        <p className="subtitulo mt-2">
          No pudimos cargar esta pantalla. Puede ser un problema momentáneo de conexión: probá de
          nuevo en unos segundos.
        </p>
        {digest && <p className="mt-3 text-xs text-slate-400">Código del error: {digest}</p>}
        <div className="mt-6 flex flex-wrap justify-center gap-2">
          <button type="button" onClick={() => retry()} className="boton-primario">
            Reintentar
          </button>
          <Link href="/agenda" className="boton-secundario">
            Volver a la agenda
          </Link>
        </div>
      </div>
    </div>
  )
}
