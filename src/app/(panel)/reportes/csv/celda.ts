/**
 * Escapa un campo para CSV (comillas dobles, separador ";" y saltos de
 * línea) y neutraliza la inyección de fórmulas: si el valor empieza con
 * = + - @ tab o CR, Excel/LibreOffice lo interpretarían como fórmula, así
 * que se le antepone un apóstrofo.
 *
 * Va en un archivo aparte porque un route.ts solo puede exportar los
 * handlers HTTP y la configuración de la ruta.
 */
export function celda(valor: string | number | null): string {
  let s = String(valor ?? '')
  if (/^[=+\-@\t\r]/.test(s)) s = "'" + s
  return /[";\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s
}
