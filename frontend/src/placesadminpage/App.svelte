<script>
  // i18n-converted
  // The Places admin page (spec 055): every town, metro and festival prefix, with
  // the sessions that use it (and, spec 062, the regions that hold the towns).
  // Site admins edit names and geography, set parents
  // (Conroe inside Houston), add metros that have no sessions of their own, rename
  // slugs (paths move, old links redirect) and delete places nothing uses.
  import { untrack } from 'svelte'
  import { SearchField, t, tn } from '../lib/index.js'
  import PlaceSheet from './PlaceSheet.svelte'
  import { matchesPlace } from './logic.js'

  let { pageData } = $props()

  let places = $state(untrack(() => pageData.places || []))
  let query = $state('')
  let editing = $state(null)
  let sheetOpen = $state(false)

  const shown = $derived(places.filter((p) => matchesPlace(p, query)))

  function edit(place) {
    editing = place
    sheetOpen = true
  }

  function saved(data) {
    if (data?.places) places = data.places
  }
</script>

<div class="places-admin">
  <div class="places-toolbar">
    <SearchField bind:value={query} placeholder={t('Search places')} wrapperClass="places-search-wrap" debounce={0} />
    <button type="button" class="places-add" id="places-add" onclick={() => edit(null)}>{t('Add a place')}</button>
  </div>

  <p class="places-count" id="places-count">{tn(shown.length, '{n} place', '{n} places')}</p>

  <table class="places-table" id="places-table">
    <thead>
      <tr>
        <th>{t('Name')}</th>
        <th>{t('Address')}</th>
        <th>{t('Inside')}</th>
        <th>{t('Area')}</th>
        <th class="num">{t('Sessions')}</th>
      </tr>
    </thead>
    <tbody>
      {#each shown as p (p.place_id)}
        <tr class="place-row" data-slug={p.slug} onclick={() => edit(p)}>
          <td>
            {p.name}
            {#if p.kind === 'festival'}<span class="place-kind">{t('Festival')}</span>{/if}
            {#if p.kind === 'region'}<span class="place-kind">{t('Region')}</span>{/if}
          </td>
          <td><a href="/sessions/{p.slug}" onclick={(e) => e.stopPropagation()}>/{p.slug}</a></td>
          <td>{p.parent?.name || ''}</td>
          <td>{[p.area, p.country].filter(Boolean).join(', ')}</td>
          <td class="num">{p.kind === 'festival' ? p.paths : p.kind === 'region' ? '' : p.town_sessions}</td>
        </tr>
      {/each}
    </tbody>
  </table>
</div>

<PlaceSheet bind:open={sheetOpen} place={editing} {places} onSaved={saved} />
