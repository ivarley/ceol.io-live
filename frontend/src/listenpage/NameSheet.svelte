<script>
  // i18n-converted
  // "I know the name" (spec 059), from the hint sheet: type the tune's name and pick
  // it, matched as a session log matches typed text (the same server matcher,
  // match_tune_core, through GET /api/tunes/match, scoped to the night when there is
  // one). A tune picked is "this is it", as a tapped candidate. Enter takes the exact
  // match when the text names one tune; otherwise, or for a name Ceol doesn't hold,
  // "Listen for tunes called “…”" gives the words as a hint (the listener knows every
  // tune on thesession.org by its main name). The iPhone's NameSheet is the same.
  import Sheet from '../lib/Sheet.svelte'
  import { t, tuneTypeName } from '../lib/i18n/index.js'
  import { nameWords } from './meter.js'

  let {
    open = $bindable(false),
    instanceId = null, // the night being logged, if any: its session's names count
    preferType = null, // the type given, if any: its tunes first
    onPick = (tune) => {}, // ({tune_id, name, type}) this is it
    onWords = (name) => {}, // only tunes with these words in their name
  } = $props()

  let q = $state('')
  let rows = $state([])
  let exact = $state(false)
  let searching = $state(false)
  let input = $state(null)
  let asked = 0
  let timer = null

  $effect(() => {
    if (!open) return
    q = ''
    rows = []
    exact = false
    setTimeout(() => input?.focus(), 50)
  })

  /** The session log's matcher for the text, as it is typed. */
  async function match(text) {
    const mine = ++asked
    if (text.trim().length < 2) {
      rows = []
      exact = false
      searching = false
      return
    }
    searching = true
    const params = new URLSearchParams({ q: text.trim(), limit: '8' })
    if (instanceId) params.set('instance', String(instanceId))
    if (preferType) params.set('prefer_type', preferType)
    try {
      const r = await fetch(`/api/tunes/match?${params}`, { credentials: 'same-origin' })
      const j = r.ok ? await r.json() : { results: [] }
      if (mine !== asked) return
      rows = (j.results || []).map((x) => ({ tune_id: x.tune_id, name: x.display_name || x.tune_name, type: x.tune_type }))
      exact = !!j.exact_match
    } catch {
      if (mine !== asked) return
      rows = []
      exact = false
    }
    searching = false
  }

  function typed() {
    clearTimeout(timer)
    timer = setTimeout(() => match(q), 200)
  }

  function pick(tune) {
    open = false
    onPick(tune)
  }

  function words() {
    open = false
    onWords(q.trim())
  }

  // Enter waits for the matcher's answer to the text as it stands, as the session
  // log's Enter does, rather than going on a stale one
  async function enter(e) {
    e.preventDefault()
    clearTimeout(timer)
    await match(q)
    if (exact && rows.length === 1) pick(rows[0])
    else if (nameWords(q).length) words()
  }
</script>

<Sheet bind:open title={t('I know the name')} cancelLabel={t('Close')} bottom>
  <form class="lp-name" id="lp-name" onsubmit={enter}>
    <input bind:this={input} id="lp-name-q" type="search" bind:value={q} oninput={typed} placeholder={t('Type the tune’s name')} autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="go" />
  </form>
  <div class="lp-name-rows" id="lp-name-rows">
    {#each rows as r (r.tune_id)}
      <button type="button" class="lp-name-row" onclick={() => pick(r)}>
        <span class="lp-name-name">{r.name}</span>
        {#if r.type}<span class="lp-row-meta">{tuneTypeName(r.type)}</span>{/if}
      </button>
    {/each}
    {#if nameWords(q).length && !(exact && rows.length === 1)}
      <button type="button" class="lp-name-row lp-name-words" id="lp-name-words" onclick={words}>
        <span>{t('Listen for tunes called “{name}”', { name: q.trim() })}</span>
      </button>
    {/if}
    {#if searching && !rows.length}<p class="lp-sub">{t('Searching…')}</p>{/if}
  </div>
</Sheet>
