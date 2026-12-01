// Sin imports a propósito: lo usan tanto el servidor como el navegador, y
// los tests lo cargan directo con Node (tests/altaTurno.test.mjs).

const PATRON_UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/** ¿Es un UUID con formato válido? Evita consultar la base con ids basura. */
export function esUuid(valor: unknown): valor is string {
  return typeof valor === 'string' && PATRON_UUID.test(valor)
}

/**
 * UUID v4 nuevo. crypto.randomUUID() solo existe en contextos seguros
 * (https o localhost): si se abre el panel por http desde otra máquina de
 * la red, se arma a mano con getRandomValues(), que sí está siempre.
 */
export function nuevoUuid(): string {
  const c = globalThis.crypto
  if (typeof c.randomUUID === 'function') return c.randomUUID()
  const b = c.getRandomValues(new Uint8Array(16))
  b[6] = (b[6]! & 0x0f) | 0x40 // versión 4
  b[8] = (b[8]! & 0x3f) | 0x80 // variante RFC 4122
  const h = Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('')
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
}
