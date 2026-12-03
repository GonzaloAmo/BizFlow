// Utilidades de fechas con zona horaria. Todas las fechas "de calendario" se expresan en la zona
// horaria de la clínica; en la base de datos se guardan como timestamptz (instantes UTC).

export interface ZonedParts {
  year: number
  month: number // 1-12
  day: number
  hour: number
  minute: number
  second: number
  /** 1 = lunes ... 7 = domingo */
  isoWeekday: number
}

const formatterCache = new Map<string, Intl.DateTimeFormat>()

function formatter(timeZone: string): Intl.DateTimeFormat {
  let f = formatterCache.get(timeZone)
  if (!f) {
    f = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hourCycle: 'h23',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
      weekday: 'short'
    })
    formatterCache.set(timeZone, f)
  }
  return f
}

const WEEKDAYS: Record<string, number> = { Mon: 1, Tue: 2, Wed: 3, Thu: 4, Fri: 5, Sat: 6, Sun: 7 }

export function partsInZone(date: Date, timeZone: string): ZonedParts {
  const map: Record<string, string> = {}
  for (const p of formatter(timeZone).formatToParts(date)) map[p.type] = p.value
  return {
    year: Number(map.year),
    month: Number(map.month),
    day: Number(map.day),
    hour: Number(map.hour) % 24,
    minute: Number(map.minute),
    second: Number(map.second),
    isoWeekday: WEEKDAYS[map.weekday] ?? 1
  }
}

const pad = (n: number) => String(n).padStart(2, '0')

/** 'YYYY-MM-DD' de un instante en la zona horaria indicada */
export function ymdInZone(date: Date, timeZone: string): string {
  const p = partsInZone(date, timeZone)
  return `${p.year}-${pad(p.month)}-${pad(p.day)}`
}

export function todayYmd(timeZone: string): string {
  return ymdInZone(new Date(), timeZone)
}

/** Minutos desde medianoche (hora local de la zona) */
export function minutesOfDay(date: Date, timeZone: string): number {
  const p = partsInZone(date, timeZone)
  return p.hour * 60 + p.minute
}

export function formatTime(date: Date | string, timeZone: string): string {
  const d = typeof date === 'string' ? new Date(date) : date
  const p = partsInZone(d, timeZone)
  return `${pad(p.hour)}:${pad(p.minute)}`
}

export function minutesToHHMM(minutes: number): string {
  const m = Math.max(0, Math.min(1440, minutes))
  return `${pad(Math.floor(m / 60))}:${pad(m % 60)}`
}

export function hhmmToMinutes(value: string): number | null {
  const match = /^(\d{1,2}):(\d{2})$/.exec(value)
  if (!match) return null
  const minutes = Number(match[1]) * 60 + Number(match[2])
  return minutes >= 0 && minutes <= 1440 ? minutes : null
}

/** Diferencia (ms) entre la hora local de la zona y UTC en un instante */
function offsetMs(date: Date, timeZone: string): number {
  const p = partsInZone(date, timeZone)
  const asUtc = Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second)
  return asUtc - Math.floor(date.getTime() / 1000) * 1000
}

/** Convierte una fecha local 'YYYY-MM-DD' + minutos desde medianoche en un instante UTC (admite DST) */
export function zonedToUtc(ymd: string, minutes: number, timeZone: string): Date {
  const [y, m, d] = ymd.split('-').map(Number)
  const naive = Date.UTC(y, m - 1, d, 0, minutes)
  let utc = naive - offsetMs(new Date(naive), timeZone)
  utc = naive - offsetMs(new Date(utc), timeZone)
  return new Date(utc)
}

export function addDays(ymd: string, days: number): string {
  const [y, m, d] = ymd.split('-').map(Number)
  const date = new Date(Date.UTC(y, m - 1, d + days))
  return `${date.getUTCFullYear()}-${pad(date.getUTCMonth() + 1)}-${pad(date.getUTCDate())}`
}

export function isoWeekdayOf(ymd: string): number {
  const [y, m, d] = ymd.split('-').map(Number)
  const wd = new Date(Date.UTC(y, m - 1, d)).getUTCDay()
  return wd === 0 ? 7 : wd
}

export function startOfWeek(ymd: string): string {
  return addDays(ymd, -(isoWeekdayOf(ymd) - 1))
}

export function startOfMonth(ymd: string): string {
  return `${ymd.slice(0, 7)}-01`
}

export function addMonths(ymd: string, months: number): string {
  const [y, m] = ymd.split('-').map(Number)
  const date = new Date(Date.UTC(y, m - 1 + months, 1))
  return `${date.getUTCFullYear()}-${pad(date.getUTCMonth() + 1)}-01`
}

/** Las 6 semanas (42 días) que cubre el calendario mensual */
export function monthGrid(ymd: string): string[] {
  const first = startOfWeek(startOfMonth(ymd))
  return Array.from({ length: 42 }, (_, i) => addDays(first, i))
}

export function diffDays(a: string, b: string): number {
  const [ay, am, ad] = a.split('-').map(Number)
  const [by, bm, bd] = b.split('-').map(Number)
  return Math.round((Date.UTC(by, bm - 1, bd) - Date.UTC(ay, am - 1, ad)) / 86400000)
}

const utcDate = (ymd: string) => {
  const [y, m, d] = ymd.split('-').map(Number)
  return new Date(Date.UTC(y, m - 1, d, 12))
}

export function formatDayLong(ymd: string): string {
  return new Intl.DateTimeFormat('es-ES', { timeZone: 'UTC', weekday: 'long', day: 'numeric', month: 'long' }).format(utcDate(ymd))
}

export function formatDayShort(ymd: string): string {
  return new Intl.DateTimeFormat('es-ES', { timeZone: 'UTC', weekday: 'short', day: 'numeric' }).format(utcDate(ymd))
}

export function formatDayFull(ymd: string): string {
  return new Intl.DateTimeFormat('es-ES', {
    timeZone: 'UTC', weekday: 'long', day: 'numeric', month: 'long', year: 'numeric'
  }).format(utcDate(ymd))
}

export function formatMonthYear(ymd: string): string {
  return new Intl.DateTimeFormat('es-ES', { timeZone: 'UTC', month: 'long', year: 'numeric' }).format(utcDate(ymd))
}

export function formatDateTime(date: Date | string, timeZone: string): string {
  const d = typeof date === 'string' ? new Date(date) : date
  return `${new Intl.DateTimeFormat('es-ES', { timeZone, day: '2-digit', month: '2-digit', year: 'numeric' }).format(d)} ${formatTime(d, timeZone)}`
}

export function formatDateShortTz(date: Date | string, timeZone: string): string {
  const d = typeof date === 'string' ? new Date(date) : date
  return new Intl.DateTimeFormat('es-ES', { timeZone, weekday: 'short', day: 'numeric', month: 'short' }).format(d)
}

export const WEEKDAY_NAMES = ['Lunes', 'Martes', 'Miércoles', 'Jueves', 'Viernes', 'Sábado', 'Domingo']
export const WEEKDAY_SHORT = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom']
