<script>
  // i18n-converted
  // The certainty meter as the iPhone shows it (spec 061; the layout both keep to is
  // spec 059's "The meter's screens"), for the Listen page and a night's logger
  // alike: the clock and the link, the hints given ("Listening for jigs called
  // “kesh”", whose ✕ clears them), then one main state: starting up, no tune playing,
  // not a tune (a minute counting down), figuring out the tune, or sure of it.
  // Figuring: the candidates (any can be tapped: this is it; always five rows tall,
  // so nothing under them moves, and following the hints at once), then the one
  // button "Give a hint", which opens the hint sheet (HintSheet: the next tune has
  // started, this isn't a tune, I know the name (NameSheet), this is a …). Sure: the tune, with
  // wrong tune (thumbs down), right tune (thumbs up: a person's check) and next tune
  // under it; its name opens the tune. What has been shown so far goes once sure.
  // What a tap leads to is the page's: it passes the handlers, and `sure` (what goes
  // under the sure tune) and `noTune` (under "No tune playing").
  import { t, formatNumber, tuneTypeName } from '../lib/i18n/index.js'
  import { bar, candidates } from './meter.js'
  import { clock } from './listening.svelte.js'
  import HintSheet from './HintSheet.svelte'
  import NameSheet from './NameSheet.svelte'
  import { pluralTypeName } from '../livelabels.js'

  let {
    listening,
    night = false, // a night's session is preferred: say which candidates are new to it
    instanceId = null, // that night: "I know the name" matches with its session's names
    onTapThis = (c) => listening.send(listening.meter.tapThis(c.tune_id, c)),
    onWrong = () => listening.send(listening.meter.wrongTune()),
    onRight = () => listening.send(listening.meter.rightTune()),
    onChanged = () => listening.send(listening.meter.tuneChanged()),
    onType = (type) => listening.send(listening.meter.sayType(type)),
    onName = (name) => listening.send(listening.meter.sayName(name)),
    onClearHints = () => {
      listening.meter.clearHints()
      listening.send(null)
    },
    onNotTune = () => listening.send(listening.meter.toggleNotTune()),
    onOpen = null, // (tuneId) the sure tune's name was tapped
    sure = null,
    noTune = null,
  } = $props()

  // The Meter is a plain object; the Listening's `version` is bumped after every
  // change to it, so this follows it.
  const view = $derived.by(() => {
    listening.version
    const meter = listening.meter
    const s = meter.state
    const sureId = meter.confirmed
    const mine = s && sureId != null ? (s.top || []).find((c) => c.tune_id === sureId) : null
    return {
      showing: meter.showing,
      state: s,
      // a hint given shows at once: the candidates it rules out go before the
      // listener's next state does the same
      rows: s ? candidates(s).filter((c) => meter.allows(c)) : [],
      wasName: meter.wasName,
      changed: meter.mayHaveChanged,
      sureId,
      sureName: meter.confirmedName || (sureId != null ? t('Tune {id}', { id: sureId }) : ''),
      sureType: meter.confirmedType,
      sureNew: !!(mine && mine.outside && night),
      approved: sureId != null && meter.approved === sureId,
      typeSaid: meter.typeSaid,
      nameSaid: meter.nameSaid,
      noSuchName: !!(s && meter.nameSaid && s.name === meter.nameSaid && s.name_matches === 0),
      canNext: meter.canSayNext,
      notTuneLeft: meter.notTuneLeftS(),
    }
  })

  let hinting = $state(false)
  let naming = $state(false)

  /** The hints given, as a line: "Listening for jigs called “kesh”". */
  function hintLine(v) {
    if (v.noSuchName) return t('No tune’s name has “{name}”', { name: v.nameSaid })
    const types = v.typeSaid ? pluralTypeName(v.typeSaid).toLowerCase() : null
    if (types && v.nameSaid) return t('Listening for {types} called “{name}”', { types, name: v.nameSaid })
    if (v.nameSaid) return t('Listening for tunes called “{name}”', { name: v.nameSaid })
    return t('Listening for {types}', { types })
  }

  /** Always this many candidate rows tall, so what is under them doesn't move. */
  const ROWS = 5

  const pct = (p) => formatNumber(p || 0, { style: 'percent', maximumFractionDigits: 0 })
  const tuneName = (c) => c.name || t('Tune {id}', { id: c.tune_id })
</script>

<div class="lp-status">
  <span class="lp-dot" class:is-off={listening.status !== 'live' || listening.cutOff} aria-hidden="true"></span>
  <span class="lp-num">{clock(listening.clockS)}</span>
  {#if view.state && view.state.tuneness != null}
    <span class="lp-tuneness">{t('sounds like a tune {n}%', { n: Math.round(view.state.tuneness * 100) })}</span>
  {/if}
</div>
<p class="lp-linktext" class:lp-warn={listening.warn} id="lp-link">{listening.linkText}</p>
{#if listening.error}<p class="lp-error" role="alert">{listening.error}</p>{/if}
{#if view.typeSaid || view.nameSaid}
  <div class="lp-hints-said" class:is-warn={view.noSuchName} id="lp-hints-said">
    <span>{hintLine(view)}</span>
    <button type="button" class="lp-hints-clear" id="lp-hints-clear" onclick={onClearHints} title={t('Clear the hints')} aria-label={t('Clear the hints')}>✕</button>
  </div>
{/if}

<div class="lp-meter" id="lp-meter" data-showing={view.showing}>
  {#if view.showing === 'waiting'}
    <p class="lp-big"><span class="lp-spinner" aria-hidden="true"></span>{t('Starting up…')}</p>
  {:else if view.showing === 'noTune'}
    <p class="lp-big">{t('No tune playing')}</p>
    <p class="lp-sub lp-num">{pct(view.state.none)}</p>
    {@render noTune?.()}
  {:else if view.showing === 'notTune'}
    <p class="lp-big"><svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M10 9v6M14 9v6" /></svg>{t('Not a tune')}</p>
    <p class="lp-sub" id="lp-not-tune-left">{t('Listening for a tune again in {time}', { time: clock(view.notTuneLeft) })}</p>
    <div class="lp-figuring-taps">
      <button type="button" class="lp-hint-button is-on" id="lp-not-tune" aria-pressed="true" onclick={onNotTune}>{t("This isn't a tune")}</button>
      <button type="button" class="lp-next" id="lp-next" title={t('Next tune')} aria-label={t('Next tune')} onclick={onChanged}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5l10 7-10 7V5zM18 5v14" /></svg>
      </button>
    </div>
  {:else if view.showing === 'figuring'}
    <p class="lp-big"><span class="lp-spinner" aria-hidden="true"></span>{t('Figuring out the tune…')}</p>
    <!-- held open when empty, so the candidates don't move when it comes and goes -->
    <p class="lp-sub lp-changed">{view.changed && view.wasName ? t('The tune may have changed (was {name}).', { name: view.wasName }) : '\u00a0'}</p>
    <div class="lp-rows" id="lp-candidates">
      {#each view.rows as c (c.tune_id)}
        <button type="button" class="lp-row" class:is-weak={c.weak} class:is-shown={c.tune_id === view.state.shown && !view.changed} onclick={() => onTapThis(c)}>
          <span class="lp-row-text">
            <span class="lp-row-name">{tuneName(c)}</span>
            <span class="lp-row-meta">
              {[tuneTypeName(c.type), c.outside && night ? t('new to this session') : null, pct(c.p)].filter(Boolean).join(' · ')}
            </span>
          </span>
          <span class="lp-bar" role="img" aria-label={t('{n} percent', { n: Math.round(c.p * 100) })}>
            {#each bar(c.p) as cell, i (i)}<span class="lp-cell is-{cell}"></span>{/each}
          </span>
        </button>
      {/each}
      {#each Array(Math.max(0, ROWS - view.rows.length)) as _, i (i)}
        <div class="lp-row is-empty" aria-hidden="true"></div>
      {/each}
    </div>
    <button type="button" class="lp-give-hint" id="lp-give-hint" aria-haspopup="dialog" onclick={() => (hinting = true)}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 18h6M10 21h4M12 3a6 6 0 0 0-3.6 10.8c.7.5 1.1 1.3 1.1 2.2h5c0-.9.4-1.7 1.1-2.2A6 6 0 0 0 12 3z" /></svg>
      {t('Give a hint')}
    </button>
  {:else}
    <div class="lp-sure" id="lp-sure">
      <svg class="lp-check" viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="10" /><path d="M7.5 12.5l3 3 6-6.5" /></svg>
      <span class="lp-sure-text">
        {#if onOpen}
          <button type="button" class="lp-sure-name lp-sure-open" id="lp-sure-name" onclick={() => onOpen(view.sureId)}>{view.sureName}</button>
        {:else}
          <span class="lp-sure-name" id="lp-sure-name">{view.sureName}</span>
        {/if}
        {#if view.sureType || view.sureNew}
          <span class="lp-row-meta">{[tuneTypeName(view.sureType), view.sureNew ? t('new to this session') : null].filter(Boolean).join(' · ')}</span>
        {/if}
      </span>
    </div>
    <div class="lp-sure-taps">
      <button type="button" id="lp-wrong" title={t('Wrong tune')} aria-label={t('Wrong tune')} onclick={onWrong}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M17 14V3H8.3a2 2 0 0 0-1.9 1.4l-2.3 7A2 2 0 0 0 6 14h4.5l-.8 3.6a2 2 0 0 0 2 2.4L17 14zM17 3h3v11h-3" /></svg>
      </button>
      <button type="button" id="lp-right" class:is-on={view.approved} title={t('Right tune')} aria-label={t('Right tune')} aria-pressed={view.approved} onclick={onRight}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10v11h8.7a2 2 0 0 0 1.9-1.4l2.3-7A2 2 0 0 0 18 10h-4.5l.8-3.6a2 2 0 0 0-2-2.4L7 10zM7 21H4V10h3" /></svg>
      </button>
      <button type="button" id="lp-changed" title={t('Next tune')} aria-label={t('Next tune')} onclick={onChanged}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5l10 7-10 7V5zM18 5v14" /></svg>
      </button>
    </div>
    {@render sure?.({ id: view.sureId, name: view.sureName, type: view.sureType })}
  {/if}
</div>

<HintSheet bind:open={hinting} typeSaid={view.typeSaid} canNext={view.canNext}
  onNext={onChanged} {onNotTune} onKnowName={() => (naming = true)} {onType} />
<NameSheet bind:open={naming} {instanceId} preferType={view.typeSaid} onPick={onTapThis} onWords={onName} />

{#if view.showing !== 'sure' && view.state && (view.state.history || []).length}
  <h3 class="kit-group-head">{t('Shown so far')}</h3>
  <div class="lp-history">
    {#each [...view.state.history].reverse() as h (h.from_ms + ':' + h.tune_id)}
      <div class="lp-history-line"><span class="lp-num">{clock(h.from_ms / 1000)}</span> · {h.name || t('Tune {id}', { id: h.tune_id })}</div>
    {/each}
  </div>
{/if}
