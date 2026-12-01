import type { Metadata } from 'next'
import Link from 'next/link'
import { IconoBuscar } from '@/componentes/Iconos'

export const metadata: Metadata = {
  title: 'Página no encontrada',
}

/** 404: rutas que no existen y cualquier notFound() de la app. */
export default function NoEncontrado() {
  return (
    <main className="grid min-h-dvh place-items-center bg-lienzo px-6 py-12">
      <div className="tarjeta-sombra w-full max-w-md p-7 text-center">
        <span className="mx-auto grid size-12 place-items-center rounded-xl2 bg-marca-50 text-marca-500 dark:bg-marca-500/10 dark:text-marca-300">
          <IconoBuscar className="size-6" />
        </span>
        <p className="rotulo-seccion mt-4">Error 404</p>
        <h1 className="titulo-pagina mt-1">No encontramos lo que buscabas</h1>
        <p className="subtitulo mt-2">
          La página no existe o el registro ya no está disponible (por ejemplo, un paciente que
          fue eliminado).
        </p>
        <div className="mt-6 flex flex-wrap justify-center gap-2">
          <Link href="/agenda" className="boton-primario">
            Ir a la agenda
          </Link>
          <Link href="/pacientes" className="boton-secundario">
            Ver pacientes
          </Link>
        </div>
      </div>
    </main>
  )
}
