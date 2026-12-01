'use client'

import { useRouter } from 'next/navigation'
import { useActionState } from 'react'
import { IconoAlerta } from '@/componentes/Iconos'
import BotonEnviar from '@/componentes/BotonEnviar'
import BotonGoogle from '@/componentes/BotonGoogle'
import { clienteNavegador } from '@/lib/supabase/navegador'
import { mensajeDeError } from '@/lib/supabase/mensajes'
import { volverSeguro } from './volverSeguro'

interface EstadoLogin {
  error?: string
}

export default function FormularioLogin({
  volver,
  errorInicial,
}: {
  volver: string
  errorInicial?: string
}) {
  const router = useRouter()

  const [estado, accion] = useActionState<EstadoLogin, FormData>(async (_prev, fd) => {
    const email = String(fd.get('email') ?? '').trim()
    const password = String(fd.get('password') ?? '')
    if (!email || !password) return { error: 'Ingresá tu email y tu contraseña.' }

    const supabase = clienteNavegador()
    const { error } = await supabase.auth.signInWithPassword({ email, password })
    if (error) return { error: mensajeDeError(error) }

    // Revalidamos acá también: el prop podría venir de otro lado en el futuro.
    router.replace(volverSeguro(volver))
    router.refresh()
    return {}
  }, errorInicial ? { error: errorInicial } : {})

  return (
    <div className="space-y-5">
      <form action={accion} className="space-y-5" noValidate>
        {estado.error && (
          <div className="aviso-error" role="alert">
            <IconoAlerta className="size-5 shrink-0" />
            <span>{estado.error}</span>
          </div>
        )}

        <div>
          <label htmlFor="email" className="etiqueta">
            Email
          </label>
          <input
            id="email"
            name="email"
            type="email"
            autoComplete="email"
            required
            autoFocus
            placeholder="vos@centro.com.ar"
            className="campo"
          />
        </div>

        <div>
          <label htmlFor="password" className="etiqueta">
            Contraseña
          </label>
          <input
            id="password"
            name="password"
            type="password"
            autoComplete="current-password"
            required
            placeholder="••••••••"
            className="campo"
          />
        </div>

        <BotonEnviar className="boton-primario w-full py-3" cargando="Entrando…">
          Entrar
        </BotonEnviar>
      </form>

      <div className="flex items-center gap-3 text-xs text-slate-400">
        <span className="h-px flex-1 bg-linea" />
        O
        <span className="h-px flex-1 bg-linea" />
      </div>

      <BotonGoogle volver={volver} />
    </div>
  )
}
