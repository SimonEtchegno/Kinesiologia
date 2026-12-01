'use client' // Los error boundaries tienen que ser Client Components.

import { useEffect } from 'react'
import './globals.css'

/**
 * Último recurso: falló el layout raíz. Reemplaza todo el documento, así que
 * define su propio <html>/<body>, importa los estilos y aplica el tema.
 */
export default function ErrorGlobal({
  error,
  retry,
}: {
  error: unknown
  retry: () => void
}) {
  useEffect(() => {
    console.error(error)
  }, [error])

  // Mismo criterio de tema que el script del layout raíz.
  useEffect(() => {
    try {
      const t = localStorage.getItem('tema')
      if (t === 'dark' || (!t && window.matchMedia('(prefers-color-scheme: dark)').matches)) {
        document.documentElement.classList.add('dark')
      }
    } catch {
      // Sin localStorage: queda en modo claro.
    }
  }, [])

  return (
    <html lang="es" suppressHydrationWarning>
      <body>
        <title>Algo salió mal · Kinesio</title>
        <main className="grid min-h-dvh place-items-center bg-lienzo px-6 py-12">
          <div className="tarjeta-sombra w-full max-w-md p-7 text-center">
            <h1 className="titulo-pagina">Algo salió mal</h1>
            <p className="subtitulo mt-2">
              La aplicación tuvo un error inesperado. Probá de nuevo; si sigue pasando, recargá la
              página.
            </p>
            <div className="mt-6 flex flex-wrap justify-center gap-2">
              <button type="button" onClick={() => retry()} className="boton-primario">
                Reintentar
              </button>
              {/* <a> y no <Link>: si el layout raíz falló, mejor una carga completa. */}
              <a href="/agenda" className="boton-secundario">
                Volver a la agenda
              </a>
            </div>
          </div>
        </main>
      </body>
    </html>
  )
}
