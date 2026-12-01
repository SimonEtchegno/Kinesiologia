'use client'

import Link from 'next/link'
import { useState } from 'react'
import { IconoAlerta } from '@/componentes/Iconos'
import { vaciarDatosClinicos } from './acciones'

/** Lo que hay que escribir para habilitar el borrado definitivo. */
const PALABRA = 'BORRAR'

/**
 * Vacía pacientes, turnos y observaciones del centro para poder cargar
 * datos reales. Mantiene las cuentas y los horarios: no hace falta
 * volver a entrar.
 */
export default function VaciarDatos() {
  const [confirmando, setConfirmando] = useState(false)
  const [enCurso, setEnCurso] = useState(false)
  const [texto, setTexto] = useState('')
  const [error, setError] = useState<string | null>(null)

  const habilitado = texto.trim() === PALABRA && !enCurso

  async function confirmar() {
    if (texto.trim() !== PALABRA) return
    setEnCurso(true)
    setError(null)
    try {
      // Si sale bien, el server action redirige a /pacientes.
      const resultado = await vaciarDatosClinicos()
      if (resultado?.error) {
        setError(resultado.error)
        setEnCurso(false)
      }
    } catch {
      setError('No se pudieron borrar los datos. Revisá tu conexión y probá de nuevo.')
      setEnCurso(false)
    }
  }

  function cancelar() {
    setConfirmando(false)
    setTexto('')
    setError(null)
  }

  if (confirmando) {
    return (
      <div className="rounded-lg border border-rose-300 bg-rose-50/60 p-4 dark:border-rose-500/40 dark:bg-rose-500/10">
        <div className="flex items-start gap-3">
          <IconoAlerta className="size-5 shrink-0 text-rose-600 dark:text-rose-300" />
          <div>
            <p className="font-semibold text-rose-900 dark:text-rose-200">
              ¿Borrar tus pacientes y turnos?
            </p>
            <p className="mt-1 text-sm text-rose-800 dark:text-rose-200/90">
              Se van a borrar <strong>tus</strong> turnos, tus observaciones y las fichas que
              cargaste y no atendió nadie más. Los datos de las demás profesionales, las
              cuentas y los horarios de atención quedan como están.
            </p>
            <p className="mt-2 text-sm font-semibold text-rose-900 dark:text-rose-200">
              Esto es irreversible: no hay forma de recuperar la historia clínica borrada.
            </p>
            <p className="mt-1 text-sm text-rose-800 dark:text-rose-200/90">
              Antes de seguir, te recomendamos{' '}
              <Link href="/reportes" className="font-semibold underline underline-offset-2">
                exportar el CSV desde Reportes
              </Link>{' '}
              para tener una copia.
            </p>
          </div>
        </div>

        {error && (
          <div className="aviso-error mt-4" role="alert">
            <IconoAlerta className="size-5 shrink-0" />
            <span>{error}</span>
          </div>
        )}

        <div className="mt-4">
          <label htmlFor="confirmar-vaciado" className="etiqueta">
            Para confirmar, escribí <strong>{PALABRA}</strong>
          </label>
          <input
            id="confirmar-vaciado"
            type="text"
            value={texto}
            onChange={(e) => setTexto(e.target.value)}
            disabled={enCurso}
            autoComplete="off"
            autoCapitalize="characters"
            spellCheck={false}
            placeholder={PALABRA}
            className="campo max-w-xs"
          />
        </div>

        <div className="mt-4 flex flex-wrap gap-2">
          <button
            type="button"
            onClick={confirmar}
            disabled={!habilitado}
            className="boton boton-chico bg-rose-600 text-white hover:bg-rose-700 active:bg-rose-800 disabled:cursor-not-allowed disabled:opacity-55 dark:bg-rose-600 dark:hover:bg-rose-500"
          >
            {enCurso ? 'Borrando…' : 'Borrar definitivamente'}
          </button>
          <button
            type="button"
            onClick={cancelar}
            disabled={enCurso}
            className="boton-fantasma boton-chico"
          >
            No, dejarlo así
          </button>
        </div>
      </div>
    )
  }

  return (
    <button type="button" onClick={() => setConfirmando(true)} className="boton-peligro boton-chico">
      Vaciar mis pacientes y turnos
    </button>
  )
}
