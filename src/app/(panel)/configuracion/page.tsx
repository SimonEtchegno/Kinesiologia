import Link from 'next/link'
import { IconoDerecha, IconoReloj, IconoSede } from '@/componentes/Iconos'
import { Encabezado } from '@/componentes/ui'
import { exigirSesion } from '@/lib/sesion'
import {
  FormCentro,
  FormClave,
  FormMiDuracion,
  FormMisDatos,
  FormMisReservas,
  FormReservas,
  FormWhatsapp,
} from './FormulariosConfig'
import VaciarDatos from './VaciarDatos'

export default async function PaginaConfiguracion() {
  const sesion = await exigirSesion()

  return (
    <div className="mx-auto max-w-3xl">
      <Encabezado titulo="Configuración" descripcion={sesion.centro.nombre} />

      <div className="space-y-5">
        {/* Accesos */}
        <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
          <Link
            href="/configuracion/horarios"
            className="tarjeta flex items-center gap-4 p-5 transition-colors hover:border-marca-300 hover:bg-marca-50/40"
          >
            <span className="grid size-10 shrink-0 place-items-center rounded-lg bg-marca-50 text-marca-600">
              <IconoReloj />
            </span>
            <span className="min-w-0 flex-1">
              <span className="block font-semibold text-slate-900">Horarios de atención</span>
              <span className="block text-sm text-slate-500">
                Los días y franjas en que atendés
              </span>
            </span>
            <IconoDerecha className="size-5 shrink-0 text-slate-300" />
          </Link>

          {sesion.esAdmin && (
            <Link
              href="/configuracion/sedes"
              className="tarjeta flex items-center gap-4 p-5 transition-colors hover:border-marca-300 hover:bg-marca-50/40"
            >
              <span className="grid size-10 shrink-0 place-items-center rounded-lg bg-acento-50 text-acento-700">
                <IconoSede />
              </span>
              <span className="min-w-0 flex-1">
                <span className="block font-semibold text-slate-900">Sedes</span>
                <span className="block text-sm text-slate-500">
                  Los lugares donde atiende el centro
                </span>
              </span>
              <IconoDerecha className="size-5 shrink-0 text-slate-300" />
            </Link>
          )}
        </div>

        <section className="tarjeta p-5">
          <h2 className="mb-1 font-semibold text-slate-900">Mis datos</h2>
          <p className="subtitulo mb-5">Así te ven tus compañeros del centro.</p>
          <FormMisDatos perfil={sesion.perfil} />
        </section>

        <section className="tarjeta p-5">
          <h2 className="mb-1 font-semibold text-slate-900">Contraseña</h2>
          <p className="subtitulo mb-5">Cambiala cuando quieras.</p>
          <FormClave />
        </section>

        {sesion.esAdmin && (
          <section className="tarjeta p-5">
            <h2 className="mb-1 font-semibold text-slate-900">El centro</h2>
            <p className="subtitulo mb-5">Afecta a todos los profesionales.</p>
            <FormCentro centro={sesion.centro} />
          </section>
        )}

        <section className="tarjeta p-5">
          <h2 className="mb-1 font-semibold text-slate-900">Mis sesiones</h2>
          <p className="subtitulo mb-5">
            Cuánto duran tus sesiones. Cada profesional puede tener la suya.
          </p>
          <FormMiDuracion perfil={sesion.perfil} centro={sesion.centro} />
        </section>

        <section className="tarjeta p-5">
          <h2 className="mb-1 font-semibold text-slate-900">Mis turnos online</h2>
          <p className="subtitulo mb-5">
            Elegí si querés que los pacientes puedan reservarte turnos solos desde la página
            pública. Cada profesional lo decide para su propia agenda.
          </p>
          <FormMisReservas perfil={sesion.perfil} centro={sesion.centro} />
        </section>

        {sesion.esAdmin && (
          <section className="tarjeta p-5">
            <h2 className="mb-1 font-semibold text-slate-900">Turnos online del centro</h2>
            <p className="subtitulo mb-5">
              La llave general: si está cerrada, la página pública no funciona para nadie del
              centro, sin importar lo que cada una haya elegido arriba.
            </p>
            <FormReservas centro={sesion.centro} />
          </section>
        )}

        {sesion.esAdmin && (
          <section className="tarjeta p-5">
            <h2 className="mb-1 font-semibold text-slate-900">WhatsApp</h2>
            <p className="subtitulo mb-5">
              Cómo se avisa a los pacientes. El mensaje siempre lo confirmás vos antes de
              mandarlo.
            </p>
            <FormWhatsapp centro={sesion.centro} />
          </section>
        )}

        {sesion.esAdmin && (
          <section className="tarjeta p-5">
            <h2 className="mb-1 font-semibold text-slate-900">Vaciar mis pacientes y turnos</h2>
            <p className="subtitulo mb-5">
              Borra <strong>tus</strong> pacientes, turnos y observaciones para empezar de cero.
              No toca los de las demás profesionales, ni las cuentas, ni los horarios de atención.
            </p>
            <VaciarDatos />
          </section>
        )}
      </div>
    </div>
  )
}
