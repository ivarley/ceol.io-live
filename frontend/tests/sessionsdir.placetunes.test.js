import { describe, expect, it } from 'vitest'
import { csvHref, filterTunes, foldName, sharePercent, typesPresent } from '../src/sessionsdir/placetunes.js'

const TUNES = [
  { tune_id: 1, name: "Cooley's", type: 'Reel' },
  { tune_id: 2, name: 'Kesh, The', type: 'Jig' },
  { tune_id: 3, name: 'Silver Spear, The', type: 'Reel' },
  { tune_id: 4, name: "Dennis Murphy's", type: 'Polka' },
  { tune_id: 5, name: 'Odd One', type: 'Schottische' },
]

describe('typesPresent', () => {
  it('lists the types present, common ones first, unknown ones last', () => {
    expect(typesPresent(TUNES)).toEqual(['reel', 'jig', 'polka', 'schottische'])
  })
  it('is empty for nothing', () => {
    expect(typesPresent([])).toEqual([])
    expect(typesPresent(null)).toEqual([])
  })
})

describe('filterTunes', () => {
  it('filters by type, case-insensitively', () => {
    expect(filterTunes(TUNES, { type: 'reel' }).map((t) => t.tune_id)).toEqual([1, 3])
  })
  it('finds "the kesh" in "Kesh, The"', () => {
    expect(filterTunes(TUNES, { search: 'the kesh' }).map((t) => t.tune_id)).toEqual([2])
    expect(filterTunes(TUNES, { search: 'kesh' }).map((t) => t.tune_id)).toEqual([2])
  })
  it('folds a curly apostrophe', () => {
    expect(filterTunes(TUNES, { search: 'Cooley’s' }).map((t) => t.tune_id)).toEqual([1])
  })
  it('combines both and keeps the order', () => {
    expect(filterTunes(TUNES, { type: 'reel', search: 's' }).map((t) => t.tune_id)).toEqual([1, 3])
  })
})

describe('foldName', () => {
  it('moves a trailing article to the front', () => {
    expect(foldName('Silver Spear, The')).toBe('the silver spear')
  })
})

describe('sharePercent', () => {
  it('rounds, but never shows a played tune as 0%', () => {
    expect(sharePercent(0.634)).toBe(63)
    expect(sharePercent(0.004)).toBe(1)
    expect(sharePercent(0)).toBe(0)
  })
})

describe('csvHref', () => {
  it('carries the type filter', () => {
    expect(csvHref('texas', 'slip jig')).toBe('/api/places/texas/tunes?format=csv&limit=1000&type=slip+jig')
    expect(csvHref('austin')).toBe('/api/places/austin/tunes?format=csv&limit=1000')
  })
})
