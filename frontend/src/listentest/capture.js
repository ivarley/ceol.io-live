// Spec 061 stage 2: what the browser hears, as 22050 Hz chunks on the night's
// clock. The source is the microphone, or a recording file played through the
// same path (for a desktop with nobody playing, and for tests of the pipeline).
//
// The night's clock is the wall clock from the moment listening started, not the
// count of samples heard: when the page sleeps (a phone's screen goes off, Chrome
// on Android freezes a hidden tab) no audio arrives, and the next chunk is placed
// where the wall clock says, leaving a gap the link sends as a skip.
//
// Everything the browser does that matters to whether this works on a phone
// (page hidden or shown, the audio context suspended, the microphone muted, the
// wake lock lost) is reported through onEvent, for the page's log.
//
// A phone can take the microphone away while listening goes on: Android does so
// when the app or tab goes to the background. The audio keeps flowing, as silence,
// so nothing looks wrong but nothing is heard. So the microphone is watched (muted,
// ended, or nothing but exact zeros, which a live microphone never gives), and
// while it is cut off nothing is sent and the clock stands still: the audio that
// comes back is placed by the wall clock, and the link sends the gap as a skip.
// When the page is shown again the microphone is asked for afresh; if the browser
// wants a tap first, the next tap on the page does it. onHearing says which.

// i18n-converted
import { t } from '../lib/i18n/index.js'
import { Resampler, toInt16 } from './resample.js'
import { SAMPLE_RATE } from './link.js'

const GAP_S = 2 // a shortfall against the wall clock longer than this is a gap
const SILENT_S = 2 // this long of exact zeros, and the microphone has been cut off
const REOPEN_MS = 1000 // shown again and still cut off after this: ask for the microphone afresh

// The AudioContext's states, as words.
function audioState(state) {
  return (
    {
      running: t('running'),
      suspended: t('suspended'),
      interrupted: t('interrupted'),
      closed: t('closed'),
    }[state] || state
  )
}

// Copies each 128-sample render quantum out to the page, in batches.
const WORKLET = `
class Tap extends AudioWorkletProcessor {
  constructor() { super(); this.buf = new Float32Array(4096); this.n = 0 }
  process(inputs) {
    const ch = inputs[0] && inputs[0][0]
    if (ch) {
      for (let i = 0; i < ch.length; i++) {
        this.buf[this.n++] = ch[i]
        if (this.n === this.buf.length) { this.port.postMessage(this.buf); this.buf = new Float32Array(4096); this.n = 0 }
      }
    }
    return true
  }
}
registerProcessor('ceol-tap', Tap)
`

/** Where the next chunk goes on the night's clock: after the last one, unless
 * the wall clock has run more than GAP_S ahead of the audio (the page slept). */
export function placeChunk(captured, length, elapsedS, sampleRate = SAMPLE_RATE) {
  const due = Math.round(elapsedS * sampleRate) - length
  return due - captured > GAP_S * sampleRate ? due : captured
}

/** Watches the samples for a microphone that has been cut off: a run of exact
 * zeros longer than SILENT_S. `chunk` says whether a chunk is still hearing;
 * the first chunk with any sound in it ends the run. */
export class SilenceWatch {
  constructor(sampleRate = SAMPLE_RATE, silentS = SILENT_S) {
    this.limit = Math.round(silentS * sampleRate)
    this.zeros = 0
    this.sound = false
  }

  chunk(samples) {
    let sound = false
    for (let i = 0; i < samples.length; i++) {
      if (samples[i] !== 0) {
        sound = true
        break
      }
    }
    this.sound = sound // this chunk had sound in it
    this.zeros = sound ? 0 : this.zeros + samples.length
    return this.zeros <= this.limit
  }
}

/**
 * Start hearing.
 * @param {object} o
 * @param {'mic'|File} o.source
 * @param {(offset: number, pcm: Int16Array) => void} o.onChunk
 * @param {(level: number) => void} [o.onLevel] the last chunk's RMS
 * @param {(text: string) => void} [o.onEvent]
 * @param {() => void} [o.onEnded] a file source played to its end
 * @param {(hearing: boolean, why?: 'muted'|'ended'|'silent'|'tap') => void} [o.onHearing]
 *   the microphone was cut off (why), or is heard again; 'tap': it needs a tap on the page to come back
 * @returns {Promise<{stop: () => Promise<void>, captured: () => number, sampleRate: number}>}
 */
export async function startCapture({ source, onChunk, onLevel = () => {}, onEvent = () => {}, onEnded = () => {}, onHearing = () => {} }) {
  const ctx = new AudioContext()
  const resampler = new Resampler(ctx.sampleRate, SAMPLE_RATE)
  onEvent(t('Hearing at {rate} Hz, sending at {sent} Hz.', { rate: ctx.sampleRate, sent: SAMPLE_RATE }))
  const url = URL.createObjectURL(new Blob([WORKLET], { type: 'application/javascript' }))
  await ctx.audioWorklet.addModule(url)
  URL.revokeObjectURL(url)
  const tap = new AudioWorkletNode(ctx, 'ceol-tap', { numberOfInputs: 1, numberOfOutputs: 1, channelCount: 1, channelCountMode: 'explicit' })
  // The tap must reach the destination to be pulled; silently.
  const mute = ctx.createGain()
  mute.gain.value = 0
  tap.connect(mute).connect(ctx.destination)

  let stream = null
  let micSource = null
  let player = null
  let stopped = false

  // --- whether the microphone is heard -----------------------------------------
  let cut = null // null while hearing, else why: 'muted' | 'ended' | 'silent' | 'tap'
  function setCut(why) {
    if (why === cut) return
    cut = why
    onHearing(why === null, why || undefined)
  }

  async function openMic() {
    stream = await navigator.mediaDevices.getUserMedia({
      audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, channelCount: 1 },
    })
    const track = stream.getAudioTracks()[0]
    const settings = track.getSettings ? track.getSettings() : {}
    onEvent(t('Microphone: {name}, {rate} Hz.', { name: track.label || '?', rate: settings.sampleRate || '?' }))
    track.onmute = () => {
      onEvent(t('The browser muted the microphone.'))
      setCut('muted')
    }
    track.onunmute = () => {
      onEvent(t('The microphone is back.'))
      if (cut === 'muted') setCut(null)
    }
    track.onended = () => {
      onEvent(t('The microphone stopped.'))
      setCut('ended')
      if (document.visibilityState === 'visible') reopenMic()
    }
    micSource = ctx.createMediaStreamSource(stream)
    micSource.connect(tap)
    if (track.muted) setCut('muted')
  }

  // Asks for the microphone again, in place of the one that was cut off. Without
  // a tap the browser may refuse: then the next tap on the page tries again.
  let reopening = false
  async function reopenMic() {
    if (reopening || stopped || source !== 'mic') return
    reopening = true
    try {
      if (micSource) micSource.disconnect()
      if (stream) {
        for (const tr of stream.getTracks()) {
          tr.onended = tr.onmute = tr.onunmute = null
          tr.stop()
        }
      }
      micSource = null
      stream = null
      if (ctx.state !== 'running') await ctx.resume().catch(() => {})
      await openMic()
      onEvent(t('Asked for the microphone again.'))
      if (stopped) stream.getTracks().forEach((tr) => tr.stop())
      else if (!stream.getAudioTracks()[0].muted) setCut(null)
    } catch (e) {
      onEvent(t("Couldn't get the microphone back: {error}", { error: e.message }))
      setCut('tap')
    } finally {
      reopening = false
    }
  }
  const onTapReopen = () => {
    if (cut) reopenMic()
  }

  if (source === 'mic') {
    await openMic()
  } else {
    const audio = await ctx.decodeAudioData(await source.arrayBuffer())
    onEvent(t('File: {name}, {seconds}s.', { name: source.name, seconds: audio.duration.toFixed(0) }))
    player = ctx.createBufferSource()
    player.buffer = audio
    player.connect(tap)
    player.connect(ctx.destination) // you hear what it hears
    player.onended = () => onEnded()
    player.start()
  }
  // A browser starts audio only after a tap on the page. Start's own tap counts
  // (the context was made before the first await), but if it is held back anyway,
  // say so and start on the next tap rather than wait for ever.
  if (ctx.state !== 'running') {
    await Promise.race([ctx.resume(), new Promise((r) => setTimeout(r, 1500))])
    if (ctx.state !== 'running') {
      onEvent(t('The browser is holding the audio back. Tap the page to let it start.'))
      const onTap = () =>
        ctx.resume().then(() => {
          if (ctx.state === 'running') document.removeEventListener('pointerdown', onTap)
        })
      document.addEventListener('pointerdown', onTap)
    }
  }

  let started = null // performance.now() of the first sample
  let captured = 0
  const silence = new SilenceWatch(ctx.sampleRate)
  tap.port.onmessage = (ev) => {
    const now = performance.now()
    if (source === 'mic') {
      const heard = silence.chunk(ev.data)
      if (silence.sound) setCut(null)
      else if (cut || !heard) {
        if (!cut) {
          onEvent(t('Nothing but silence from the microphone. Was it cut off?'))
          setCut('silent')
        }
        return // the clock stands still; the gap is sent as a skip
      }
    }
    const out = resampler.process(ev.data)
    if (!out.length) return
    if (started === null) started = now - (out.length / SAMPLE_RATE) * 1000
    const at = placeChunk(captured, out.length, (now - started) / 1000)
    if (at > captured) onEvent(t('No audio for {seconds}s. Was the page asleep?', { seconds: ((at - captured) / SAMPLE_RATE).toFixed(1) }))
    let sum = 0
    for (let i = 0; i < out.length; i++) sum += out[i] * out[i]
    onLevel(Math.sqrt(sum / out.length))
    onChunk(at, toInt16(out))
    captured = at + out.length
  }

  // --- staying awake, and saying when we don't --------------------------------
  let wakeLock = null
  async function lockScreen() {
    if (!('wakeLock' in navigator)) {
      onEvent(t("This browser can't keep the screen on. Keep it on yourself."))
      return
    }
    try {
      wakeLock = await navigator.wakeLock.request('screen')
      onEvent(t('The screen stays on.'))
      wakeLock.addEventListener('release', () => onEvent(t('The screen may turn off again.')))
    } catch (e) {
      onEvent(t("Couldn't keep the screen on: {error}", { error: e.message }))
    }
  }
  const onVisibility = () => {
    onEvent(
      document.visibilityState === 'visible'
        ? t('Page shown. Audio is {state}.', { state: audioState(ctx.state) })
        : t('Page hidden. Audio is {state}.', { state: audioState(ctx.state) })
    )
    if (document.visibilityState === 'visible') {
      if (ctx.state === 'suspended' || ctx.state === 'interrupted') ctx.resume()
      if (!wakeLock || wakeLock.released) lockScreen()
      // Cut off while away: give the browser a moment to hand it back by itself,
      // then ask for it afresh.
      if (cut === 'ended') reopenMic()
      else if (cut) setTimeout(() => cut && document.visibilityState === 'visible' && reopenMic(), REOPEN_MS)
    }
  }
  const onFreeze = () => onEvent(t('The browser froze the page.'))
  const onResume = () => onEvent(t('The browser woke the page.'))
  ctx.onstatechange = () => onEvent(t('Audio is {state}.', { state: audioState(ctx.state) }))
  document.addEventListener('visibilitychange', onVisibility)
  document.addEventListener('freeze', onFreeze)
  document.addEventListener('resume', onResume)
  if (source === 'mic') document.addEventListener('pointerdown', onTapReopen)
  await lockScreen()

  return {
    sampleRate: ctx.sampleRate,
    captured: () => captured,
    hearing: () => !cut,
    async stop() {
      stopped = true
      document.removeEventListener('pointerdown', onTapReopen)
      document.removeEventListener('visibilitychange', onVisibility)
      document.removeEventListener('freeze', onFreeze)
      document.removeEventListener('resume', onResume)
      tap.port.onmessage = null
      if (player) {
        player.onended = null
        try {
          player.stop()
        } catch {}
      }
      if (stream) stream.getTracks().forEach((t) => t.stop())
      if (wakeLock && !wakeLock.released) await wakeLock.release().catch(() => {})
      await ctx.close().catch(() => {})
    },
  }
}
