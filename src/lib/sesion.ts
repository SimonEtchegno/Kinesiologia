import { cache } from 'react'
import { headers } from 'next/headers'
import { redirect } from 'next/navigation'
import type { Centro, Perfil } from './dominio'
import { zonaValida } from './fechas'
import { clienteServidor } from './supabase/servidor'

export interface Sesion {
  perfil: Perfil
  centro: Centro
  /**
   * Autoridad de CONFIGURACIÓN: centro, sedes, horarios, reservas online,
   * WhatsApp. No da visibilidad sobre los datos de otro profesional.
   */
  esAdmin: boolean
  /** UC-03: si es kinesiólogo, ¿el centro lo habilita a cargar turnos? */
  puedeCargarTurnos: boolean
  /**
   * ¿Ve la agenda y las fichas de todo el centro? Hoy: nadie. Va separado
   * de `esAdmin` a propósito — en un centro compartido las dueñas son las
   * dos admin y no se ven los datos entre ellas. La fuente de verdad es
   * RLS (0009): esto solo evita ofrecer en la UI algo que va a volver vacío.
   */
  veTodosLosTurnos: boolean
  /**
   * Zona IANA del centro (centros.zona_horaria, migración 0004). Si la
   * columna no existe o el valor no es válido: America/Argentina/Buenos_Aires.
   */
  zonaHoraria: string
}

/**
 * Sesión del usuario logueado, con su perfil y su centro.
 * Envuelta en cache() para resolverse una sola vez por request,
 * aunque la pidan el layout y la página.
 */
export const obtenerSesion = cache(async (): Promise<Sesion | null> => {
  const supabase = await clienteServidor()

  // El middleware ya validó el JWT con auth.getUser() y nos pasa el id por
  // header: nos ahorramos repetir ese mismo viaje de red acá. Si por algún
  // motivo la request no pasó por el middleware, volvemos al getUser()
  // normal. De cualquier forma esto es solo para construir el filtro: lo
  // que de verdad decide qué filas vuelven es RLS, con el JWT real de la
  // cookie — un id equivocado acá simplemente no encuentra nada.
  let userId = (await headers()).get('x-user-id')
  if (!userId) {
    const {
      data: { user },
    } = await supabase.auth.getUser()
    userId = user?.id ?? null
  }
  if (!userId) return null

  const consultar = (conZona: boolean) =>
    supabase
      .from('perfiles')
      .select(
        'id, centro_id, nombre, email, rol, especialidad, telefono, activo, debe_cambiar_password, ' +
          'acepta_reservas_online, duracion_turno_min, ' +
          'centro:centros(id, nombre, kinesiologos_pueden_crear_turnos, duracion_turno_min, ' +
          'reservas_publicas, whatsapp_ingreso_automatico, telefono' +
          (conZona ? ', zona_horaria' : '') +
          ')',
      )
      .eq('id', userId)
      .maybeSingle()

  let respuesta = await consultar(true)
  // Instalaciones sin la migración 0004 no tienen centros.zona_horaria:
  // en ese caso repetimos sin la columna y usamos la zona por defecto.
  if (respuesta.error && faltaColumnaZona(respuesta.error)) {
    respuesta = await consultar(false)
  }

  // Un error de la consulta (red, timeout, la base caída) NO es "sin
  // perfil": si devolviéramos null, exigirSesion cerraría la sesión de
  // alguien que está bien. Lo dejamos subir al error boundary.
  if (respuesta.error) {
    throw new Error('No se pudo leer el perfil: ' + respuesta.error.message)
  }

  // Sin tipos generados de la base, Supabase no puede inferir la forma de la fila.
  type CentroFila = Centro & { zona_horaria?: string | null }
  const data = respuesta.data as unknown as
    | (Perfil & { centro: CentroFila | CentroFila[] | null })
    | null

  if (!data || !data.activo) return null

  // La relación puede venir como objeto o como array de uno; normalizamos.
  const centroFila = Array.isArray(data.centro) ? data.centro[0] : data.centro
  if (!centroFila) return null
  const { zona_horaria: zonaCruda, ...centro } = centroFila

  const perfil: Perfil = {
    id: data.id,
    centro_id: data.centro_id,
    nombre: data.nombre,
    email: data.email,
    rol: data.rol,
    especialidad: data.especialidad,
    telefono: data.telefono,
    activo: data.activo,
    debe_cambiar_password: data.debe_cambiar_password,
    acepta_reservas_online: data.acepta_reservas_online,
    duracion_turno_min: data.duracion_turno_min,
  }

  const esAdmin = perfil.rol === 'admin'

  return {
    perfil,
    centro,
    esAdmin,
    puedeCargarTurnos: esAdmin || centro.kinesiologos_pueden_crear_turnos,
    veTodosLosTurnos: false,
    zonaHoraria: zonaValida(zonaCruda),
  }
})

/** ¿El error es "no existe la columna zona_horaria"? (base sin la migración 0004) */
function faltaColumnaZona(error: { code?: string; message?: string }): boolean {
  return (
    (error.code === '42703' || error.code === 'PGRST204' || /column/i.test(error.message ?? '')) &&
    /zona_horaria/.test(error.message ?? '')
  )
}

/** Para páginas del panel: si no hay sesión, al login. */
export async function exigirSesion(): Promise<Sesion> {
  const sesion = await obtenerSesion()
  if (!sesion) {
    const supabase = await clienteServidor()
    await supabase.auth.signOut()
    redirect('/login?error=' + encodeURIComponent('Tu usuario no tiene un centro asignado en la base de datos. Ejecutá el SQL de inicialización en Supabase.'))
  }
  return sesion
}

/** Para pantallas de administración (UC-10, UC-11, UC-12). */
export async function exigirAdmin(): Promise<Sesion> {
  const sesion = await exigirSesion()
  if (!sesion.esAdmin) redirect('/agenda')
  return sesion
}
