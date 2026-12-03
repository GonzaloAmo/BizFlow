// Utilidades de intervalos [inicio, fin) en minutos, usadas para sombrear el calendario.
export type Interval = [number, number]

export function mergeIntervals(list: Interval[]): Interval[] {
  const sorted = list.filter(([a, b]) => b > a).sort((x, y) => x[0] - y[0])
  const out: Interval[] = []
  for (const [a, b] of sorted) {
    const last = out[out.length - 1]
    if (last && a <= last[1]) last[1] = Math.max(last[1], b)
    else out.push([a, b])
  }
  return out
}

export function intersectIntervals(a: Interval[], b: Interval[]): Interval[] {
  const out: Interval[] = []
  for (const [a1, a2] of a) {
    for (const [b1, b2] of b) {
      const s = Math.max(a1, b1)
      const e = Math.min(a2, b2)
      if (e > s) out.push([s, e])
    }
  }
  return mergeIntervals(out)
}

export function complementIntervals(list: Interval[], min = 0, max = 1440): Interval[] {
  const out: Interval[] = []
  let cursor = min
  for (const [a, b] of mergeIntervals(list)) {
    if (a > cursor) out.push([cursor, Math.min(a, max)])
    cursor = Math.max(cursor, b)
  }
  if (cursor < max) out.push([cursor, max])
  return out
}

/** Reparte eventos solapados en «carriles» para dibujarlos uno junto a otro */
export function layoutLanes<T extends { start: number; end: number }>(events: T[]): (T & { lane: number; lanes: number })[] {
  const sorted = [...events].sort((a, b) => a.start - b.start || b.end - a.end)
  const result: (T & { lane: number; lanes: number })[] = []
  let cluster: (T & { lane: number; lanes: number })[] = []
  let clusterEnd = -1
  let laneEnds: number[] = []

  const flush = () => {
    for (const e of cluster) e.lanes = laneEnds.length
    result.push(...cluster)
    cluster = []
    laneEnds = []
  }

  for (const ev of sorted) {
    if (cluster.length && ev.start >= clusterEnd) flush()
    let lane = laneEnds.findIndex((end) => end <= ev.start)
    if (lane === -1) {
      lane = laneEnds.length
      laneEnds.push(ev.end)
    } else laneEnds[lane] = ev.end
    cluster.push({ ...ev, lane, lanes: 1 })
    clusterEnd = Math.max(clusterEnd, ev.end)
  }
  flush()
  return result
}
