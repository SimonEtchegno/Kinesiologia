/**
 * Destino después de loguearse. Solo aceptamos rutas internas ("/agenda",
 * "/pacientes/123?x=1"): nada de "//otro.com", "/\otro.com", "https://…" ni
 * caracteres de control, para que `volver` no sirva de open redirect.
 */
export const DESTINO_POR_DEFECTO = '/agenda'

export function volverSeguro(volver: string | null | undefined): string {
  if (!volver) return DESTINO_POR_DEFECTO
  if (!/^\/(?!\/|\\)/.test(volver)) return DESTINO_POR_DEFECTO
  // Tabs/saltos de línea los ignora el parser de URLs ("/\t/otro.com" → "//otro.com").
  if (/[\u0000-\u001f\u007f\\]/.test(volver)) return DESTINO_POR_DEFECTO
  return volver
}
