<script>
  // i18n-converted
  // "Give a hint" (spec 059): everything a person can tell the meter while it figures
  // out the tune, behind its one button, in a sheet docked to the bottom on a phone
  // (the iPhone's HintSheet is the same). In order (HINTS in meter.js): the next tune
  // has started; this isn't a tune (a song, an air, tuning); I know the name (opens
  // NameSheet, to type it as into a session log); this is a … (its type, a grid of
  // every type; "Any type" clears one given). Each does its work and closes the
  // sheet. Hints to come (common or not, the key) are more sections here.
  import Sheet from '../lib/Sheet.svelte'
  import { t, tuneTypeName } from '../lib/i18n/index.js'
  import { HINTS, SAYABLE_TYPES } from './meter.js'

  let {
    open = $bindable(false),
    typeSaid = null,
    canNext = false,
    onNext = () => {},
    onNotTune = () => {},
    onKnowName = () => {}, // open the name sheet
    onType = (type) => {}, // (type or null)
  } = $props()

  function act(fn) {
    open = false
    fn()
  }

  function sayType(type) {
    if ((type || null) !== typeSaid) act(() => onType(type))
    else open = false
  }
</script>

<Sheet bind:open title={t('Give a hint')} cancelLabel={t('Close')} bottom>
  <div class="lp-hints" id="lp-hints">
    {#each HINTS as hint (hint)}
      {#if hint === 'next'}
        <button type="button" class="lp-hint-row" id="lp-hint-next" disabled={!canNext} onclick={() => act(onNext)}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5l10 7-10 7V5zM18 5v14" /></svg>
          <span>{t('The next tune has started')}</span>
        </button>
      {:else if hint === 'notTune'}
        <button type="button" class="lp-hint-row" id="lp-hint-not-tune" onclick={() => act(onNotTune)}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9" /><path d="M10 9v6M14 9v6" /></svg>
          <span>{t("This isn't a tune")} <span class="lp-hint-aside">{t('(song, air, tuning …)')}</span></span>
        </button>
      {:else if hint === 'name'}
        <button type="button" class="lp-hint-row" id="lp-hint-name" onclick={() => act(onKnowName)}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="2.5" y="6" width="19" height="12" rx="2" /><path d="M6 10h.01M10 10h.01M14 10h.01M18 10h.01M8 14h8" /></svg>
          <span>{t('I know the name')}</span>
        </button>
      {:else if hint === 'type'}
        <section class="lp-hint" aria-labelledby="lp-hint-type">
          <h3 class="kit-group-head" id="lp-hint-type">{t('This is a …')}</h3>
          <div class="lp-hint-types" role="radiogroup" aria-labelledby="lp-hint-type">
            {#each SAYABLE_TYPES as type (type)}
              <button type="button" class="lp-hint-chip" class:is-on={typeSaid === type} data-type={type} role="radio" aria-checked={typeSaid === type} onclick={() => sayType(type)}>{tuneTypeName(type)}</button>
            {/each}
            {#if typeSaid}
              <button type="button" class="lp-hint-chip lp-hint-any" role="radio" aria-checked="false" onclick={() => sayType(null)}>{t('Any type')}</button>
            {/if}
          </div>
        </section>
      {/if}
    {/each}
  </div>
</Sheet>
