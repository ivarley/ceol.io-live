// Spec 061 stage 3: the certainty meter's rules, as the iPhone has them
// (ios/Ceol/Ceol/NightRecorder.swift), so the two say the same thing about the same
// audio. Pure: the page feeds it the service's states and a person's taps, and it
// says what to show and which taps to send.
//
// The meter is sure of a tune when a person taps it, or by itself at 100%, and lets go
// of it when the listener moves on. In Log mode (stage 4) the page logs what it is sure
// of to a night; the meter keeps the bookkeeping the iPhone keeps for that: the tune it
// logged last (sure again, it isn't logged twice), when each was logged (no tune again
// within ten minutes), and how long nothing has been a tune (a set break).
//
// A tune it logs by itself is provisional: logged, but no person has said it is right
// (the row's confidence is under 100, PROVISIONAL_CONFIDENCE). Under the sure tune are
// three taps: wrong tune, right tune (a person's check: the row is confirmed), and
// next tune (it was right or not, but it has ended: listen afresh). "Next tune" is
// offered while it is still figuring out the tune too: the tune it leans to has ended.
//
// A person can also give a hint (HINTS), from one button while it figures: that the
// next tune has started; that what is playing isn't a tune (a song, an air, tuning:
// nothing is named for a minute, NOT_TUNE_FOR_MS, or until they say so again or tap
// "Next tune"); a word or two of its name (the listener then names only tunes whose
// name has them, nameMatches, until it is sure, the tune changes, or the set ends);
// and its type (only tunes of that type and its like, TYPE_FAMILIES, until it is
// changed, cleared, or the set ends). The candidates shown follow a hint at once.

/** What the meter shows as 100%: sure by itself at this belief. */
export const SURE_AT = 0.995
/** Under this a sure tune is no longer claimed (the listener doubts at the same level). */
export const DOUBT_BELOW = 0.8
/** A sure tune stands at least this long (one step) before the listener can take it back. */
export const HOLD_MS = 4000
/** Candidates under this belief are "weak": at most two of them, faded. */
export const WEAK_BELOW = 0.05
/** A tune logged from here isn't logged by itself again for this long. */
export const RELOG_AFTER_MS = 600 * 1000
/** "Not a tune" this many states running (4 s each) before the set can end (the
 * iPhone's figure, from night 143: 3 steps caught 27 of 28 set breaks). */
export const END_SET_AFTER_STEPS = 3
/** The confidence a tune logged by the meter itself is given: under 100, which is a
 * person's word (Confirm, or the meter's "right tune"). */
export const PROVISIONAL_CONFIDENCE = 99

/** Every type thesession.org files tunes under, the commonest first: the types a
 * person can say. */
export const SAYABLE_TYPES = [
  'reel', 'jig', 'hornpipe', 'polka', 'slide', 'slip jig', 'march', 'waltz',
  'barndance', 'strathspey', 'mazurka', 'three-two',
]
/** A type said lets in the types like it: a reel may be played as a hornpipe or a
 * march, a jig as a slide or a slip jig (thesession.org files hop jigs as slip jigs). */
export const TYPE_FAMILIES = [
  ['reel', 'hornpipe', 'march', 'barndance', 'strathspey'],
  ['jig', 'slide', 'slip jig'],
  ['polka'],
  ['waltz', 'mazurka'],
  ['three-two'],
]
/** The hints a person can give, in the order the hint sheet lists them. Each is a
 * section of the sheet; one to come (common or not, the key) is another entry here,
 * its section in HintSheet.svelte, and its tap. */
export const HINTS = ['next', 'notTune', 'name', 'type']

/** A name's words, for matching (the listener's name_words, the phone's Decider):
 * lower case, accents and apostrophes gone ("Mason's" -> "masons"), and without
 * "the", "a", "an". */
export function nameWords(text) {
  const s = String(text || '')
    .normalize('NFKD')
    .replace(/[^\x00-\x7f]/g, '')
    .toLowerCase()
    .replace(/'/g, '')
  return s
    .split(/[^a-z0-9]+/)
    .filter((w) => w && w !== 'the' && w !== 'a' && w !== 'an')
}

/** Every word given starts a word of the name ("kesh" -> "The Kesh"). */
export function nameMatches(hintWords, name) {
  if (!hintWords.length) return false
  const words = nameWords(name)
  return hintWords.every((h) => words.some((w) => w.startsWith(h)))
}
/** The type and its like, lower case. */
export function typeFamily(type) {
  const k = String(type || '').toLowerCase()
  if (!k) return []
  return TYPE_FAMILIES.find((f) => f.includes(k)) || [k]
}
/** "This isn't a tune" lasts this long, then the meter listens for a tune again. */
export const NOT_TUNE_FOR_MS = 60 * 1000

/** More sure that nothing is being played as a tune than that anything is. */
export function notATune(s) {
  return (s.none ?? 1) > 0.5
}

/** The tune shown may have changed: no tune is claimed until the meter hears which. */
export function mayHaveChanged(s) {
  return s.changing != null && !notATune(s)
}

/** The candidate rows: every strong one, and at most two weak ones. */
export function candidates(s) {
  const top = s.top || []
  const strong = top.filter((c) => c.p >= WEAK_BELOW)
  const weak = top.filter((c) => c.p < WEAK_BELOW).slice(0, 2)
  return [...strong.map((c) => ({ ...c, weak: false })), ...weak.map((c) => ({ ...c, weak: true }))]
}

/** How many of the bar's ten cells are on, and their colour. */
export function bar(p) {
  const on = Math.max(0, Math.min(10, Math.round(p * 10)))
  return Array.from({ length: 10 }, (_, i) => (i >= on ? 'off' : i < 5 ? 'low' : i < 8 ? 'mid' : 'high'))
}

export class Meter {
  constructor() {
    this.state = null // the last state from the service
    this.confirmed = null // the tune it is sure of
    this.confirmedName = null
    this.confirmedType = null
    this.confirmedAfterMs = 0
    this.changedFrom = null // {tune_id, name} after "Tune changed"
    this.wrong = new Set() // said to be wrong: never sure of by itself again this run
    this.notATuneSteps = 0 // states running that said "not a tune"
    this.logged = null // Log mode: the tune last logged (or found logged) from here
    this.loggedRow = null // its row in the night, when this page added it
    this.loggedAuto = false // it logged that row by itself: provisional until a person checks
    this.approved = null // the tune a person said is right (tapped it, or "right tune")
    this.loggedAt = new Map() // tune_id -> when it was logged from here (ms)
    this.typeSaid = null // the type a person said ('jig'), or null
    this.nameSaid = null // a word or two of the name a person gave ('kesh'), or null
    this.notTuneUntil = null // a person said "this isn't a tune": until when (ms), or null
    this.outbox = [] // taps the meter makes by itself, for the page to send
  }

  /** The taps the meter made by itself since last asked ("not a tune" over, a type let go). */
  takeOutbox() {
    const out = this.outbox
    this.outbox = []
    return out
  }

  /** A person said "this isn't a tune", and its minute isn't up. */
  get notTune() {
    return this.notTuneUntil != null
  }

  /** Whole seconds of "this isn't a tune" left. */
  notTuneLeftS(now = Date.now()) {
    return this.notTuneUntil == null ? 0 : Math.max(0, Math.ceil((this.notTuneUntil - now) / 1000))
  }

  /** The clock moves on: "this isn't a tune" ends when its minute is up (the tap to
   * send goes to the outbox). */
  tick(now = Date.now()) {
    if (this.notTuneUntil != null && now >= this.notTuneUntil) this.outbox.push(this.sayNotTune(false, true))
  }

  /** waiting | notTune | noTune | figuring | sure */
  get showing() {
    if (this.notTune) return 'notTune'
    if (this.confirmed != null) return 'sure'
    if (!this.state) return 'waiting'
    if (notATune(this.state)) return 'noTune'
    return 'figuring'
  }

  /** "The tune may have changed (was …)": the name it was, or null. */
  get wasName() {
    if (this.changedFrom) return this.changedFrom.name || null
    const s = this.state
    if (s && mayHaveChanged(s)) return s.changing.name || null
    return null
  }

  get mayHaveChanged() {
    return !!this.changedFrom || (!!this.state && mayHaveChanged(this.state))
  }

  /**
   * A state from the service. When it became sure of a tune by itself, returns
   * {tune, log}: the candidate, and whether it is one to log (not the tune logged last,
   * which is only shown as sure again). Otherwise null.
   */
  received(s, now = Date.now()) {
    this.state = s
    this.notATuneSteps = notATune(s) ? this.notATuneSteps + 1 : 0
    this.tick(now)
    if (this.notTune) return null
    // the set has ended: the hints given were for its tunes
    if (this.notATuneSteps >= END_SET_AFTER_STEPS) this.clearHints()
    const c = this.confirmed
    if (c != null && (s.t_ms || 0) > this.confirmedAfterMs + HOLD_MS) {
      const mine = (s.top || []).find((x) => x.tune_id === c)
      if (s.shown !== c || notATune(s) || mayHaveChanged(s) || (mine ? mine.p : 0) < DOUBT_BELOW) this.confirmed = null
    }
    if (this.changedFrom && (notATune(s) || (s.shown != null && s.shown !== this.changedFrom.tune_id))) this.changedFrom = null
    return this.selfConfirm(s, now)
  }

  /** Sure by itself at 100%: never a tune said to be wrong, nor another one logged
   * from here in the last ten minutes. */
  selfConfirm(s, now = Date.now()) {
    if (this.confirmed != null || notATune(s) || mayHaveChanged(s)) return null
    const c = (s.top || []).find((x) => x.tune_id === s.shown)
    if (!c || c.p < SURE_AT || this.wrong.has(c.tune_id)) return null
    if (c.tune_id === this.logged) {
      this.sure(c)
      return { tune: c, log: false }
    }
    if (now - (this.loggedAt.get(c.tune_id) ?? -Infinity) < RELOG_AFTER_MS) return null
    this.sure(c)
    return { tune: c, log: true }
  }

  /** Log mode: the tune was logged (row: the row this page added, or null when someone
   * else had logged it already; auto: the meter logged it by itself, so it is
   * provisional). */
  markLogged(tuneId, row = null, now = Date.now(), auto = false) {
    this.logged = tuneId
    this.loggedRow = row
    this.loggedAuto = auto && row != null
    this.loggedAt.set(tuneId, now)
  }

  /** Log mode ends: nothing is logged from here any more. */
  forgetLogged() {
    this.logged = null
    this.loggedRow = null
    this.loggedAuto = false
  }

  /** The night's open set can end: no tune for long enough, and the log's last row a
   * tune. `ordered` is the night's rows in order. */
  canEndSet(ordered) {
    if (!this.state || !notATune(this.state) || this.notATuneSteps < END_SET_AFTER_STEPS) return false
    const last = ordered[ordered.length - 1]
    return !!last && last.record_type !== 'break'
  }

  /** "It's called kesh": only tunes whose name has those words; empty or null, any
   * name. Returns the tap to send. */
  sayName(name) {
    const text = String(name || '').trim().replace(/\s+/g, ' ')
    this.nameSaid = nameWords(text).length ? text : null
    return { type: 'tap', action: 'name', name: this.nameSaid }
  }

  /** Whether a person has given a type or a name. */
  get hinted() {
    return this.typeSaid != null || this.nameSaid != null
  }

  /** A candidate fits the hints given (the listener lets go of those that don't at
   * the next state; the meter shows that at once). */
  allows(c) {
    if (this.typeSaid && !typeFamily(this.typeSaid).includes(String(c.type || '').toLowerCase())) return false
    if (this.nameSaid && !nameMatches(nameWords(this.nameSaid), c.name)) return false
    return true
  }

  /** Let go of a name given (it has done its work, or the tune has moved on): its
   * tap goes to the outbox. */
  clearName() {
    if (this.nameSaid) this.outbox.push(this.sayName(null))
  }

  /** Let go of every hint given: their taps go to the outbox. */
  clearHints() {
    this.clearName()
    if (this.typeSaid) this.outbox.push(this.sayType(null))
  }

  /** "It's a jig": only that type and its like; the same type again, or null, any type.
   * Returns the tap to send. */
  sayType(type) {
    const k = type ? String(type).toLowerCase() : null
    this.typeSaid = k && k !== this.typeSaid ? k : null
    return { type: 'tap', action: 'type', tune_type: this.typeSaid, types: typeFamily(this.typeSaid) }
  }

  /** "This isn't a tune" (on: nothing is named for NOT_TUNE_FOR_MS), or listen for a
   * tune again (off; `auto`: its minute was up). Returns the tap to send. A type said
   * goes with the set this ends. */
  sayNotTune(on, auto = false, now = Date.now()) {
    this.notTuneUntil = on ? now + NOT_TUNE_FOR_MS : null
    if (on) {
      this.confirmed = null
      this.changedFrom = null
      this.clearHints()
    }
    const tap = { type: 'tap', action: 'not_tune', on: !!on }
    if (auto) tap.auto = true
    return tap
  }

  /** The "This isn't a tune" button: on, or off again. */
  toggleNotTune(now = Date.now()) {
    return this.sayNotTune(!this.notTune, false, now)
  }

  sure(c) {
    this.confirmed = c.tune_id
    this.confirmedName = c.name || null
    this.confirmedType = c.type || null
    this.confirmedAfterMs = this.state ? this.state.t_ms || 0 : 0
    this.changedFrom = null
    if (this.approved !== c.tune_id) this.approved = null
    // a name given has found its tune
    this.clearName()
  }

  /** A person taps a candidate, or names the tune ("I know the name": `known`, its
   * name and type, as it may not be a candidate): this is it. Returns the tap to send. */
  tapThis(tuneId, known = null) {
    const top = (this.state && this.state.top) || []
    const c = top.find((x) => x.tune_id === tuneId) || { tune_id: tuneId, name: known?.name, type: known?.type }
    this.sure(c)
    this.approved = tuneId
    return { type: 'tap', action: 'this', tune_id: tuneId, shown: top.map((x) => x.tune_id) }
  }

  /** "Right tune": a person says the sure tune is what is playing. Returns the tap to
   * send (the listener holds on to it, as for a tapped candidate). In Log mode the
   * page confirms the row it logged, or logs the tune if it hasn't been. */
  rightTune() {
    const c = this.confirmed
    if (c == null) return null
    this.approved = c
    this.loggedAuto = false
    const top = (this.state && this.state.top) || []
    return { type: 'tap', action: 'this', tune_id: c, shown: top.map((x) => x.tune_id) }
  }

  /** "Wrong tune": the sure tune isn't what is playing. Returns the tap to send. In
   * Log mode the page first takes back the row it logged (`loggedRow`), if any. */
  wrongTune() {
    const c = this.confirmed
    if (c == null) return null
    this.wrong.add(c)
    this.confirmed = null
    if (this.approved === c) this.approved = null
    if (this.logged === c) {
      this.forgetLogged()
      this.loggedAt.delete(c)
    }
    return { type: 'tap', action: 'none', shown: [c], why: 'wrong' }
  }

  /** "Next tune": the tune has ended and another is playing; the listener lets go of
   * it at once and listens afresh. The sure tune, or while figuring, the one it leans
   * to. A sure tune stays logged, checked or not. */
  tuneChanged() {
    // "this isn't a tune": next means listen for a tune again
    if (this.notTune) return this.sayNotTune(false)
    let c = this.confirmed
    let name = this.confirmedName
    if (c == null) {
      const top = (this.state && this.state.top) || []
      const lead = top.find((x) => x.tune_id === this.state.shown) || top[0]
      if (!lead) return null
      c = lead.tune_id
      name = lead.name || null
    }
    this.changedFrom = { tune_id: c, name }
    this.confirmed = null
    // the name given was the last tune's
    this.clearName()
    return { type: 'tap', action: 'none', shown: [c], why: 'changed' }
  }

  /** Whether "Next tune" has a tune to let go of. */
  get canSayNext() {
    if (this.confirmed != null) return true
    if (this.notTune) return true
    return !!(this.state && (this.state.top || []).length)
  }
}

/**
 * Whether the night's latest set (the last one with tunes, open or ended) has this tune
 * as its last or second-to-last tune: someone else listening at the same session logged
 * it already. `ordered` is the night's rows in order (`record_type` 'tune' | 'break').
 */
export function latestSetEndsWith(tuneId, ordered) {
  return latestSetRow(tuneId, ordered) != null
}

/** That row (see latestSetEndsWith), or null. */
export function latestSetRow(tuneId, ordered) {
  const latest = []
  for (let i = ordered.length - 1; i >= 0; i--) {
    const r = ordered[i]
    if (r.record_type === 'break') {
      if (!latest.length) continue // the break that ended it
      break
    }
    latest.push(r)
  }
  return latest.slice(0, 2).find((r) => r.tune_id === tuneId) || null
}

// --- Recent Tunes Heard: kept in this browser --------------------------------

export const RECENT_KEY = 'ceol.recentTunesHeard'
export const RECENT_KEEP = 50
export const RECENT_SAME_MS = 600 * 1000

/** The list with this hearing added: newest first; the same tune again within ten
 * minutes is one hearing. */
export function addRecent(list, tune) {
  const last = list[0]
  if (last && last.tune_id === tune.tune_id && tune.heard_at - last.heard_at < RECENT_SAME_MS) return list
  return [tune, ...list].slice(0, RECENT_KEEP)
}

export function loadRecent(storage = globalThis.localStorage) {
  try {
    const list = JSON.parse(storage.getItem(RECENT_KEY) || '[]')
    return Array.isArray(list) ? list.filter((x) => x && Number.isInteger(x.tune_id)) : []
  } catch {
    return []
  }
}

export function saveRecent(list, storage = globalThis.localStorage) {
  try {
    if (list.length) storage.setItem(RECENT_KEY, JSON.stringify(list))
    else storage.removeItem(RECENT_KEY)
  } catch {}
}
