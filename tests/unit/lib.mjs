// Mini utilidades de prueba (sin dependencias)
export const results = []
export function check(name, ok, detail = '') {
  results.push([name, !!ok])
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${ok ? '' : ' :: ' + String(detail).slice(0, 300)}`)
}
export function summary() {
  const pass = results.filter((r) => r[1]).length
  console.log(`${pass} / ${results.length}`)
  if (pass !== results.length) process.exitCode = 1
}
