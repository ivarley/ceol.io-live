<script>
  // i18n-converted
  // A place page's Tunes tab (spec 062): what the sessions in a town, metro or
  // region actually play, most common first. The ranking is the server's
  // (GET /api/places/<slug>/tunes, every session weighing the same); this narrows it
  // by type and name and shows, for a tune, which sessions play it and how often.
  //
  // Fetched the first time the tab is opened, not embedded: most visits to a place
  // page are for its sessions, and the rollup is the heavier query.
  import { untrack } from 'svelte'
  import { SearchField, Seg, LoadError, t, tn, tuneTypeName } from '../lib/index.js'
  import { csvHref, filterTunes, sharePercent, typesPresent } from './placetunes.js'

  let { place, active = false } = $props()

  let data = $state(null)
  let loadError = $state(false)
  let retrying = $state(false)
  let started = false
  let type = $state('')
  let search = $state('')
  let openId = $state(null)

  function load() {
    retrying = loadError
    const url = `/api/places/${encodeURIComponent(place.slug)}/tunes?detail=sessions&limit=1000`
    return fetch(url, { credentials: 'same-origin' })
      .then((r) => r.json())
      .then((d) => {
        if (!d.success) throw new Error(d.error || 'place tunes load failed')
        data = d
        loadError = false
      })
      .catch((e) => {
        console.error('Error loading place tunes:', e)
        loadError = true
      })
      .finally(() => (retrying = false))
  }

  $effect(() => {
    if (active && !started) {
      started = true
      untrack(() => load())
    }
  })

  const sessionsByPath = $derived(Object.fromEntries((data?.sessions || []).map((s) => [s.path, s])))
  const types = $derived(typesPresent(data?.tunes))
  const shown = $derived(filterTunes(data?.tunes, { type, search }))
  const scoredCount = $derived((data?.sessions || []).filter((s) => s.scored).length)
  const anyLogged = $derived((data?.sessions || []).some((s) => s.logged_nights > 0))

  const typeOptions = $derived([
    { id: '', label: t('All') },
    ...types.map((x) => ({ id: x, label: tuneTypeName(x.replace(/(^|\s)\S/g, (c) => c.toUpperCase())) })),
  ])

  function toggle(tuneId) {
    openId = openId === tuneId ? null : tuneId
  }

  function openDrawer(tune) {
    if (!(window.TuneDetailModal && window.TuneDetailModal.show)) return
    window.TuneDetailModal.show({ tuneId: tune.tune_id, scope: null, tuneName: tune.name, tuneType: tune.type || '' })
  }
</script>

<div class="place-tunes" id="place-tunes">
  {#if !data}
    <div class="loading-message" id="place-tunes-loading">
      {#if loadError}<LoadError message={t("Couldn't load the tunes.")} onRetry={load} {retrying} />{:else}{t('Loading')}<span class="loading-dots">...</span>{/if}
    </div>
  {:else if !anyLogged || !data.tunes.length}
    <div class="no-sessions" id="place-tunes-empty">{t('No logged nights here yet.')}</div>
  {:else}
    <div class="place-tunes-controls">
      <SearchField bind:value={search} id="place-tunes-search" debounce={0} placeholder={t('Search tunes')} />
      {#if types.length > 1}
        <Seg
          options={typeOptions}
          value={type}
          onSelect={(id) => (type = id)}
          idAttr="data-type"
          segClass="place-tunes-types"
          aria-label={t('Tune type')} />
      {/if}
    </div>

    <div class="session-count" id="place-tunes-count">
      {tn(shown.length, '{n} tune', '{n} tunes')}
    </div>

    <ol class="place-tunes-list" id="place-tunes-list">
      {#each shown as tune (tune.tune_id)}
        <li class="place-tune" class:open={openId === tune.tune_id} data-tune-id={tune.tune_id}>
          <button type="button" class="place-tune-row" aria-expanded={openId === tune.tune_id} onclick={() => toggle(tune.tune_id)}>
            <span class="place-tune-name">{tune.name}</span>
            <span class="place-tune-meta">
              {#if tune.type}<span class="place-tune-type">{tuneTypeName(tune.type)}</span>{/if}
              <span class="place-tune-sessions">{tn(tune.sessions, 'at {n} session', 'at {n} sessions')}</span>
            </span>
          </button>
          {#if openId === tune.tune_id}
            <div class="place-tune-detail">
              <ul class="place-tune-where">
                {#each tune.by_session as b (b.path)}
                  <li>
                    <a href="/sessions/{b.path}/tunes/{tune.tune_id}">{sessionsByPath[b.path]?.name || b.path}</a>
                    <span class="place-tune-share">{t('on {percent}% of nights', { percent: sharePercent(b.share) })}</span>
                  </li>
                {/each}
              </ul>
              <button type="button" class="place-tune-open" onclick={() => openDrawer(tune)}>{t('Tune details')}</button>
            </div>
          {/if}
        </li>
      {/each}
    </ol>

    <p class="place-tunes-note" id="place-tunes-note">
      {tn(scoredCount, 'Ordered by how often each tune is played at the {n} session here with at least {min} logged nights, each session counting the same.', 'Ordered by how often each tune is played at the {n} sessions here with at least {min} logged nights, each session counting the same.', { min: data.min_logged_nights })}
      <a href={csvHref(place.slug, type)} id="place-tunes-csv" download>{t('Download as CSV')}</a>
      · <a href="/help/data">{t('About this data')}</a>
    </p>
  {/if}
</div>
