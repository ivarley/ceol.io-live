/* Pure helpers for a place page's Tunes tab (spec 062): what the sessions in a town,
 * metro or region play, ranked by GET /api/places/<slug>/tunes. The server ranks;
 * these only narrow and label, so they can be tested without it. */

// The order the type filter lists the types in: the common ones first.
const TYPE_ORDER = [
  'reel',
  'jig',
  'polka',
  'hornpipe',
  'slide',
  'slip jig',
  'waltz',
  'barndance',
  'strathspey',
  'march',
  'mazurka',
  'three-two',
]

/** The tune types present, in TYPE_ORDER (unknown types after, by name). Values
 * are lower-case, as the filter compares them. */
export function typesPresent(tunes) {
  const seen = new Set((tunes || []).map((t) => (t.type || '').toLowerCase()).filter(Boolean))
  const known = TYPE_ORDER.filter((x) => seen.has(x))
  const rest = [...seen].filter((x) => !TYPE_ORDER.includes(x)).sort()
  return [...known, ...rest]
}

// "Kesh, The" and "The Kesh" are the same search: fold thesession.org's trailing
// article and the curly quotes a phone keyboard types.
export function foldName(s) {
  return String(s || '')
    .toLowerCase()
    .replace(/[‘’]/g, "'")
    .replace(/^(.*), (the|an|a)$/, '$2 $1')
    .trim()
}

/** The tunes that pass the type filter ('' = all) and the search. Order kept. */
export function filterTunes(tunes, { type = '', search = '' } = {}) {
  const q = foldName(search)
  return (tunes || []).filter((t) => {
    if (type && (t.type || '').toLowerCase() !== type) return false
    if (q && !foldName(t.name).includes(q)) return false
    return true
  })
}

/** A session's share of nights as a whole percent, at least 1 when it was played
 * at all (0.004 is "played", not "0%"). */
export function sharePercent(share) {
  if (!share) return 0
  return Math.max(1, Math.round(share * 100))
}

/** The CSV link for what the tab shows: the type filter travels, the search can't. */
export function csvHref(slug, type = '') {
  const params = new URLSearchParams({ format: 'csv', limit: '1000' })
  if (type) params.set('type', type)
  return `/api/places/${encodeURIComponent(slug)}/tunes?${params}`
}
