import type { Metadata } from 'next'
import { notFound } from 'next/navigation'
import { Encabezado } from '@/componentes/ui'
import { pacientePorId } from '@/lib/datos'
import { exigirSesion } from '@/lib/sesion'
import { clienteServidor } from '@/lib/supabase/servidor'
import FormularioPaciente from '../../FormularioPaciente'
import { esUuid } from '@/lib/uuid'

export async function generateMetadata({
  params,
}: {
  params: Promise<{ id: string }>
}): Promise<Metadata> {
  const { id } = await params
  if (!esUuid(id)) return { title: 'Paciente no encontrado' }
  const supabase = await clienteServidor()
  const paciente = await pacientePorId(supabase, id)
  if (!paciente) return { title: 'Paciente no encontrado' }
  return {
    title: `Editar ${paciente.apellido}, ${paciente.nombre}`,
  }
}

export default async function PaginaEditarPaciente({
  params,
}: {
  params: Promise<{ id: string }>
}) {
  const { id: pacienteId } = await params
  await exigirSesion()
  if (!esUuid(pacienteId)) notFound()
  const supabase = await clienteServidor()

  const paciente = await pacientePorId(supabase, pacienteId)

  if (!paciente) notFound()

  return (
    <div className="mx-auto max-w-3xl">
      <Encabezado
        titulo="Editar paciente"
        descripcion={paciente.apellido + ', ' + paciente.nombre}
      />
      <FormularioPaciente paciente={paciente} />
    </div>
  )
}
