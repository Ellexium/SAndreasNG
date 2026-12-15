<template>
  <div class="sa-menu" v-bng-scoped-nav="{ type: 'container' }">
    <header class="sa-header">
      <span>Traffic and Pursuit</span>
      <div v-if="creatingTraffic || deployingHelicopter" class="sa-header-status" role="status">
        <span v-if="creatingTraffic" class="sa-status-badge">Creating traffic...</span>
        <span v-if="deployingHelicopter" class="sa-status-badge">Deploying Helicopter...</span>
      </div>
    </header>
    <div class="sa-scroll" v-bng-ui-nav-scroll>
      <section class="sa-section">
        <button type="button" class="sa-heading" v-bng-on-ui-nav:ok.asMouse.focusRequired :aria-expanded="sections.vehicle" @click="toggleSection('vehicle')">{{ sections.vehicle ? '▾' : '▸' }} Vehicle Manager</button>
        <template v-if="sections.vehicle">
        <div class="sa-content">
          <div class="sa-note">Spawn, manage and customize vehicles.</div>
          <BngButton class="sa-full" :accent="ACCENTS.outlined" :disabled="busy || !state" @click="action('manager')">Toggle Vehicle Manager</BngButton>
        </div>
      </template>
      </section>
      <section class="sa-section">
        <button type="button" class="sa-heading" v-bng-on-ui-nav:ok.asMouse.focusRequired :aria-expanded="sections.traffic" @click="toggleSection('traffic')">{{ sections.traffic ? '▾' : '▸' }} Traffic Manager</button>
        <template v-if="sections.traffic">
        <div v-if="state" class="sa-content">
          <div class="sa-status">
            <div class="sa-status-title">Traffic status <strong :class="{ running: !creatingTraffic && state.startupStatus === 'active' && !state.stashed }">{{ statusLabel }}</strong></div>
            <div class="sa-counts">
              <div><strong>{{ state.active }}</strong><span>Active</span></div>
              <div><strong>{{ state.reserved }}</strong><span>Reserved</span></div>
              <div><strong>{{ state.parkedActive }}</strong><span>Parked</span></div>
            </div>
            <div v-if="state.running" class="sa-note">{{ state.parkedPool }} parked pool · {{ state.parkedDisturbed }} disturbed · {{ state.parkedPool - state.parkedActive }} parked reserve</div>
          </div>
          <div v-if="state.blocked" class="sa-notice">{{ state.blocked }}</div>
          <div v-if="state.startupError" class="sa-notice">{{ state.startupError }}</div>
          <div v-for="field in fields" :key="field.key" class="sa-field">
            <label :for="'sa-range-' + field.key">{{ field.label }}</label>
            <div class="sa-slider-row">
              <CommitSlider :id="'sa-range-' + field.key" :min="field.min" :max="maximum(field)" :step="1" :value="displayValue(field.key)" :disabled="locked(field)" @commit="v=>commit(field, v)" />
              <input type="number" :aria-label="field.label" :min="field.min" :max="maximum(field)" :step="1"
                :value="displayValue(field.key)" :disabled="locked(field)"
                @change="commit(field, $event.target)" @keydown.enter="$event.target.blur()" />
            </div>
            <div class="sa-note">{{ field.restart ? state.running ? 'Locked while running' : 'Applies on next start' : 'Changes live' }}</div>
          </div>
          <div v-if="state.running" class="sa-note">Effective active target: {{ Math.min(state.activeTarget, state.allocated) }} / {{ state.allocated }}</div>
          <section class="sa-mix">
            <h3>Traffic Mix</h3>
            <div v-if="state.running" class="sa-note">Stop traffic to change the pack selection.</div>
            <label v-for="pack in packs" :key="pack.id" class="sa-pack">
              <input type="checkbox" :checked="pack.enabled" :disabled="busy || !!state.blocked || state.running || state.pendingStart || pack.count === 0" @change="changePack(pack, $event.target.checked)" />
              <span>{{ pack.id === 'vanilla' ? 'Default Vanilla' : pack.name }}</span><span class="sa-pack-count">{{ pack.count }}</span>
            </label>
            <div v-if="!packs.some(pack => pack.count > 0)" class="sa-note">No traffic vehicle packs found.</div>
          </section>
          <BngButton class="sa-full" :accent="ACCENTS.main" :disabled="busy || !!state.blocked || state.startupStatus === 'starting'" @click="action('start')">{{ state.running ? 'Restart Traffic' : 'Start Traffic' }}</BngButton>
          <BngButton class="sa-full" :accent="ACCENTS.outlined" :disabled="busy" @click="action('configuration')">Manage Traffic Configuration Options</BngButton>
          <BngButton v-if="state.running || state.pendingStart" class="sa-full" :accent="ACCENTS.secondary" :disabled="busy || !!state.blocked" @click="action('delete')">Delete Traffic</BngButton>
          <div v-if="state.parkedStatus" class="sa-note">{{ state.parkedStatus }}</div>
          <div v-if="state.settingsError" class="sa-notice">{{ state.settingsError }}</div>
        </div>
        <div v-else class="sa-content sa-note">Loading traffic settings...</div>
      </template>
      </section>
      <section class="sa-section">
        <button type="button" class="sa-heading" v-bng-on-ui-nav:ok.asMouse.focusRequired :aria-expanded="sections.pursuit" @click="toggleSection('pursuit')">{{ sections.pursuit ? '▾' : '▸' }} Helicopter Pursuit Manager</button>
        <template v-if="sections.pursuit">
        <div v-if="state?.pursuit" class="sa-content">
          <div class="sa-status sa-status-title">Helicopter status <strong :class="{ running: !!state.pursuit.mode && !state.pursuit.disabled }">{{ pursuitStatus }}</strong></div>
          <div class="sa-helicopters">
            <button v-bng-on-ui-nav:ok.asMouse.focusRequired v-for="heli in helicopters" :key="heli.model" type="button" class="sa-heli-card"
              :class="{ selected: selectedHeli === heli.model }" :aria-pressed="selectedHeli === heli.model"
              :disabled="busy || !!state.pursuit.id || !heli.available" @click="selectedHeli = heli.model">
              <img :src="encodeURI(heli.preview)" :alt="heliNames[heli.model]" />
              <span>{{ heliNames[heli.model] }}</span>
              <small v-if="!heli.available">Not installed</small>
            </button>
          </div>
          <label>Helicopter behavior</label>
          <div class="sa-mode">
            <button v-bng-on-ui-nav:ok.asMouse.focusRequired v-for="mode in ['follow', 'pursue']" :key="mode" type="button" :class="{ selected: selectedMode === mode }"
              :aria-pressed="selectedMode === mode" :disabled="busy || !!state.blocked || (!!state.pursuit.id && (!state.pursuit.mode || state.pursuit.disabled))" @click="chooseMode(mode)">{{ mode === 'follow' ? 'Follow' : 'Pursue' }}</button>
          </div>
          <div class="sa-note">{{ selectedMode === 'follow' ? 'Follow the player without hostile engagement.' : 'Actively pursue the player using available weapons.' }}</div>
          <BngButton v-if="!state.pursuit.id" class="sa-full" :accent="ACCENTS.main" :disabled="busy || !!state.blocked || !helicopters.some(h => h.available && h.model === selectedHeli)" @click="action('pursuitDeploy', selectedHeli, selectedMode)">Deploy {{ heliNames[selectedHeli] }}</BngButton>
          <section class="sa-mix">
            <h3>Aerial Tracking Camera{{ state.pursuit.cameraActive ? ' (Active)' : '' }}</h3>
            <label class="sa-pack"><input type="checkbox" :checked="state.pursuit.autoCamera" :disabled="busy" @change="action('pursuitCamera', '', $event.target.checked)" /> Automatically switch to second-person camera</label>
            <div class="sa-field">
              <label for="sa-heli-range">Camera activation distance (metres)</label>
              <div class="sa-slider-row">
                <CommitSlider id="sa-heli-range" :min="50" :max="150" :step="1" :value="pursuitRange" :disabled="hardBusy || !state.pursuit.autoCamera" @commit="commitPursuitRange" />
                <input type="number" aria-label="Camera activation distance" min="50" max="150" step="1" :value="pursuitRange" :disabled="hardBusy || !state.pursuit.autoCamera" @change="commitPursuitRange($event.target.value)" @keydown.enter="$event.target.blur()" />
              </div>
            </div>
            <div v-if="!state.pursuit.cameraAvailable" class="sa-note">Automatic tracking requires EllexCam second-person camera support.</div>
          </section>
          <section class="sa-mix">
            <h3>Helicopter Respawning</h3>
            <label class="sa-pack"><input type="checkbox" :checked="state.pursuit.autoRespawn" :disabled="busy" @change="action('pursuitRespawn', '', $event.target.checked)" /> Automatically respawn crashed helicopter</label>
            <div class="sa-field">
              <label for="sa-heli-respawn">Respawn delay (seconds)</label>
              <div class="sa-slider-row">
                <CommitSlider id="sa-heli-respawn" :min="5" :max="120" :step="1" :value="respawnDelay" :disabled="hardBusy || !state.pursuit.autoRespawn" @commit="commitRespawnDelay" />
                <input type="number" aria-label="Respawn delay" min="5" max="120" step="1" :value="respawnDelay" :disabled="hardBusy || !state.pursuit.autoRespawn" @change="commitRespawnDelay($event.target.value)" @keydown.enter="$event.target.blur()" />
              </div>
            </div>
          </section>
          <BngButton v-if="state.pursuit.id" class="sa-full" :accent="ACCENTS.secondary" :disabled="busy || !!state.blocked" @click="action('pursuitDelete')">Delete Helicopter</BngButton>
        </div>
      </template>
      </section>
      <div v-if="notice" role="status" class="sa-notice">{{ notice }}</div>
      <div v-if="readError" role="status" class="sa-notice">{{ readError }}</div>
      <BngButton v-if="readError && !uncertain" class="sa-full" :accent="ACCENTS.outlined" @click="invalidate">Refresh settings</BngButton>
    </div>
    <div v-if="state && (state.running || state.pendingStart)" class="sa-footer sa-note" role="status">Traffic resources could still be loading and may take a minute to finish</div>
  </div>
</template>

<script setup>
import { vBngOnUiNav, vBngScopedNav, vBngUiNavScroll } from '@/common/directives'
import { computed, nextTick, onMounted, onUnmounted, reactive, ref } from 'vue'
import CommitSlider from '../sangcarconfig/CommitSlider.vue'
import { call } from '../sangvehicles/luaRequest.js'
import { BngButton, ACCENTS } from '@/common/components/base'

const fields = [
  { key: 'pool', label: 'Total pool capacity (Active + Reserved)', min: 10, max: 200, restart: true },
  { key: 'activeTarget', label: 'Active cars target', min: 0, max: 200 },
  { key: 'parkedBudget', label: 'Parked cars pool', min: 0, max: 300, restart: true },
  { key: 'range', label: 'Population radius (metres)', min: 150, max: 600 },
]
const state = ref(null)

const sectionKey = 'sandreasng.sections.v1'
const sections = reactive({ vehicle: false, traffic: false, pursuit: false })
try {
  const saved = JSON.parse(window.localStorage.getItem(sectionKey) || '{}')
  for (const key of Object.keys(sections)) sections[key] = saved?.[key] === true
} catch (_) { /* Storage may be unavailable in an embedded browser. */ }
function toggleSection(key) {
  sections[key] = !sections[key]
  try { window.localStorage.setItem(sectionKey, JSON.stringify(sections)) } catch (_) { /* Session state still works. */ }
  if (sections[key] && key !== 'vehicle') invalidate()
  else scheduleLive()
}
const pendingAction = ref(null)
const uncertain = ref(false), reconciling = ref(false), readError = ref('')
const lightweight = ref(false)
const busy = computed(() => pendingAction.value !== null || reconciling.value || uncertain.value || !!readError.value || lightweight.value)
const parameterNames = new Set(['setting','pursuitRange','pursuitRespawnDelay'])
const hardBusy = computed(() => uncertain.value || !!readError.value || (!lightweight.value && busy.value))
const pendingParameters = []
const creatingTraffic = computed(() => pendingAction.value === 'start' || state.value?.startupStatus === 'starting')
const deployingHelicopter = computed(() => pendingAction.value === 'pursuitDeploy')
const statusLabels = { starting: 'Starting Traffic', active: 'Active', stopped: 'Stopped', failed: 'Startup failed', incomplete: 'Audio startup incomplete' }
const statusLabel = computed(() => creatingTraffic.value ? 'Starting Traffic' : state.value?.stashed ? 'Stashed for mission' : statusLabels[state.value?.startupStatus])
const catalog = ref([])
const packs = computed(() => [...catalog.value].sort((a, b) => a.id === 'vanilla' ? -1 : b.id === 'vanilla' ? 1 : a.name.localeCompare(b.name)))
const helicopters = ref([])
const heliNames = { hunter: 'Hunter', polmav: 'Police Maverick', maverick: 'Maverick' }
const selectedHeli = ref('polmav')
const selectedMode = ref('follow')
const heliRangeDraft = ref(null)
const pursuitRange = computed(() => heliRangeDraft.value ?? state.value?.pursuit?.range ?? 100)
const respawnDraft = ref(null)
const respawnDelay = computed(() => respawnDraft.value ?? state.value?.pursuit?.respawnDelay ?? 15)
const pursuitStatus = computed(() => {
  const p = state.value?.pursuit
  if (deployingHelicopter.value) return 'Deploying Helicopter...'
  if (!p?.id) return 'Inactive'
  if (p.disabled) {
    if (p.respawnRemaining == null || p.respawnRemaining === false) return 'Crashed'
    return p.respawnRemaining > 0 ? `Respawning in ${p.respawnRemaining}s` : 'Waiting for off-screen respawn'
  }
  return p.mode === 'pursue' ? 'Pursuing player' : p.mode === 'follow' ? 'Following player' : p.mode === 'hover' ? 'Hovering' : 'AI stopped' 
})
const draft = reactive({})
const notice = ref('')
let timer, mounted = false, reading = false, dirty = false, scheduled = false
let generation = 0
function revision() { return state.value?.catalogRevision ?? -1 }
function accept(next) {
  if (!next || typeof next.catalogRevision !== 'number' || !next.pursuit) throw new Error('Invalid traffic snapshot')
  if (next.packs !== undefined) catalog.value = Array.isArray(next.packs) ? next.packs : []
  if (Array.isArray(next.helicopters)) helicopters.value = next.helicopters
  acceptPursuit(next.pursuit)
  if (!state.value) state.value = next
  else {
    for (const key of Object.keys(state.value)) if (!(key in next)) delete state.value[key]
    Object.assign(state.value, next)
  }
}
function acceptPursuit(pursuit) {
  if (pursuit.id) {
    selectedHeli.value = pursuit.model
    if (['follow', 'pursue'].includes(pursuit.mode)) selectedMode.value = pursuit.mode
  } else if (!helicopters.value.some(h => h.model === selectedHeli.value && h.available)) {
    const first = helicopters.value.find(h => h.available)
    if (first) selectedHeli.value = first.model
  }
}
function liveScope() {
  return [state.value?.startupStatus === 'starting' || !!(sections.traffic && state.value?.running),
    sections.traffic, !!(sections.pursuit && state.value?.pursuit?.id)]
}
function scheduleLive() {
  clearTimeout(timer)
  if (!mounted || reading || dirty || pendingAction.value || readError.value || uncertain.value) return
  const [traffic,,pursuit] = liveScope()
  if (traffic || pursuit) timer = setTimeout(() => read(false), 1000)
}
function scheduleRead() {
  if (!mounted || !dirty || reading || scheduled || pendingAction.value || uncertain.value) return
  clearTimeout(timer)
  scheduled = true
  Promise.resolve().then(() => { scheduled = false; read(true) })
}
function invalidate() {
  if (!mounted || uncertain.value) return
  dirty = true
  scheduleRead()
}
function clearDrafts() {
  for (const key of Object.keys(draft)) delete draft[key]
  heliRangeDraft.value = null
  respawnDraft.value = null
}
async function read(full) {
  if (!mounted || reading || pendingAction.value || uncertain.value) return
  if (dirty) full = true
  const scope = full ? null : liveScope()
  if (!full && !scope[0] && !scope[2]) return
  dirty = false
  reading = true
  const token = generation
  try {
    const next = await call('envTrafficUI', full ? 'getVueTrafficState' : 'getVueTrafficLive', full ? [revision()] : scope)
    if (!mounted || token !== generation || dirty) return
    if (full) {
      accept(next)
      if (reconciling.value && !pendingParameters.length) {
        clearDrafts(); reconciling.value = false; lightweight.value = false
      }
    } else {
      if (!next || (scope[0] && !next.traffic) || (scope[2] && !next.pursuit)) throw new Error('Invalid live traffic snapshot')
      if (scope[0]) {
        Object.assign(state.value, next.traffic)
        // Lua omits nil fields; explicitly clear previous optional values.
        state.value.startupError = next.traffic.startupError
        state.value.pendingStart = next.traffic.pendingStart
        if (scope[1]) state.value.parkedStatus = next.traffic.parkedStatus
      }
      if (scope[2]) {
        const p = next.pursuit
        Object.assign(state.value.pursuit, p)
        for (const key of ['id','model','mode','disabled','respawnRemaining']) state.value.pursuit[key] = p[key]
        acceptPursuit(state.value.pursuit)
      }
    }
    readError.value = ''
  } catch (error) {
    if (mounted && token === generation && !dirty) {
      readError.value = 'Traffic settings could not be refreshed. ' + error.message
      pendingParameters.length = 0
      clearDrafts(); reconciling.value = false; lightweight.value = false
    }
  } finally {
    reading = false
    if (mounted && lightweight.value && reconciling.value && pendingParameters.length && !pendingAction.value) {
      reconciling.value = false
      action(...pendingParameters.shift())
    } else if (dirty) scheduleRead()
    else scheduleLive()
  }
}
async function action(name, key = '', value = false) {
  if (!mounted || uncertain.value || readError.value || !state.value) return
  const parameter = parameterNames.has(name)
  if (pendingAction.value || reconciling.value) {
    if (parameter && lightweight.value) pendingParameters.push([name,key,value])
    return
  }
  if (lightweight.value && !parameter) return
  lightweight.value = parameter
  clearTimeout(timer)
  generation++
  notice.value = ''
  try {
    do {
      pendingAction.value = name
      const heavy = name === 'start' || name === 'pursuitDeploy'
      if (heavy) {
        // Preserve the existing paint-before-work behavior for heavy actions.
        await nextTick()
        await new Promise(resolve => setTimeout(resolve, 125))
        if (!mounted) return
      }
      const result = await call('envTrafficUI','vueTrafficAction',[name,key,value],heavy ? 60000 : 15000)
      if (!mounted) return
      if (typeof result?.ok !== 'boolean') throw new Error('Invalid traffic action acknowledgement')
      if (!result.ok) {
        notice.value = result.message || 'Action failed.'
        pendingParameters.length = 0
        break
      }
      if (!pendingParameters.length) break
      ;[name,key,value] = pendingParameters.shift()
    } while (mounted)
    if (mounted) { reconciling.value = true; dirty = true }
  } catch (error) {
    if (mounted) {
      uncertain.value = true
      lightweight.value = false
      pendingParameters.length = 0
      clearDrafts()
      notice.value = 'Action outcome unknown. Close and reopen this page before further actions.'
      console.error('[SAndreasNG] traffic action',error)
    }
  } finally {
    pendingAction.value = null
    scheduleRead()
  }
}
function locked(field) { return hardBusy.value || !!state.value.blocked || state.value.pendingStart || (field.restart && state.value.running) }
function displayValue(key) {
  const value = draft[key] ?? state.value[key]
  return key === 'activeTarget' ? Math.min(value, displayValue('pool')) : value
}
function maximum(field) { return field.key === 'activeTarget' ? displayValue('pool') : field.max }
function clearDraft(key) { if (!busy.value) delete draft[key] }
function commit(field, input) {
  const value = typeof input === 'object' ? input.value : input
  const n = Number(value)
  if (value === '' || !Number.isFinite(n) || locked(field)) { clearDraft(field.key); if (typeof input === 'object') input.value = displayValue(field.key); return }
  const normalized = Math.max(field.min, Math.min(maximum(field), Math.round(n)))
  if (typeof input === 'object') input.value = normalized
  if (normalized === displayValue(field.key)) return
  draft[field.key] = normalized
  action('setting', field.key, normalized)
}
function chooseMode(mode) {
  if (state.value.pursuit.id) action('pursuitMode', '', mode)
  else selectedMode.value = mode
}
function commitPursuitRange(value) {
  const n = Number(value)
  if (value === '' || !Number.isFinite(n)) { heliRangeDraft.value = null; return }
  const normalized = Math.max(50, Math.min(150, Math.round(n)))
  if (hardBusy.value || normalized === pursuitRange.value) return
  heliRangeDraft.value = normalized
  action('pursuitRange', '', normalized)
}
function commitRespawnDelay(value) {
  const n = Number(value)
  if (value === '' || !Number.isFinite(n)) { respawnDraft.value = null; return }
  const normalized = Math.max(5, Math.min(120, Math.round(n)))
  if (hardBusy.value || normalized === respawnDelay.value) return
  respawnDraft.value = normalized
  action('pursuitRespawnDelay', '', normalized)
}
function changePack(pack, enabled) { action('pack', pack.id, enabled) }
onMounted(() => { mounted = true; window.bridge.events.on('EnvTrafficTrafficChanged', invalidate); invalidate() })
onUnmounted(() => { mounted = false; pendingParameters.length=0; generation++; clearTimeout(timer); window.bridge.events.off('EnvTrafficTrafficChanged', invalidate) })
</script>

<style scoped>
.sa-menu { box-sizing: border-box; display: flex; flex-direction: column; width: 100%; height: 100%; min-height: 65vh; overflow: hidden; font-family: Overpass, sans-serif; color: #fff; background: var(--bng-off-black, rgba(15,15,15,.95)); border-radius: 6px; }
.sa-menu * { box-sizing: border-box; }
.sa-footer { flex: 0 0 auto; border-top: 1px solid #414141; padding: .75em 1em; }
.sa-header { flex:0 0 auto; padding:.75em 1em; font-size:1.2em; font-weight:700; border-bottom:2px solid #dc731f; display:flex; align-items:center; justify-content:space-between; gap:.5em; }
.sa-header-status { margin-left: auto; display: flex; justify-content: flex-end; flex-wrap: wrap; gap: .35rem; }
.sa-status-badge { background: rgba(255,255,255,.16); border-radius: 4px; color: #fff; font-size: .85rem; font-weight: 500; padding: .4em .65em; white-space: nowrap; }
.sa-scroll { flex: 1 1 0; overflow-y: auto; padding: .5em; }
details { margin-bottom: .5em; border-radius: 4px; background: rgba(0,0,0,.15); }
summary { padding: .6em .75em; font-size: 1.05rem; font-weight: 600; background: rgba(255,255,255,.07); border-radius: 4px; cursor: pointer; }
summary::marker { color: var(--bng-orange-550, #f60); }
.sa-content { padding: .75em; display: flex; flex-direction: column; gap: .8em; }
.sa-status { background: rgba(255,255,255,.06); padding: .75em; border-radius: 4px; }
.sa-status-title { display: flex; justify-content: space-between; align-items: center; font-size: .9rem; color: #ccc; }
.sa-status-title strong { color: #ccc; }
.sa-status-title .running { color: #a7dca4; }
.sa-counts { display: grid; grid-template-columns: repeat(3,1fr); gap: .5em; margin: .6em 0; }
.sa-counts div { display: flex; flex-direction: column; align-items: center; background: rgba(0,0,0,.25); border-radius: 4px; padding: .4em; }
.sa-counts strong { font-size: 1.45rem; font-variant-numeric: tabular-nums; }
.sa-counts span, .sa-note { font-size: .85rem; color: #b9b9b9; }
.sa-field label { display: block; font-weight: 500; margin-bottom: .35em; }
.sa-slider-row { display: flex; align-items: center; gap: .7em; }
.sa-slider-row input[type=number] { width: 5.2em; background: #20242c; border: 0; border-bottom: 1px solid #aaa; color: #fff; padding: .35em .45em; font: inherit; }
.sa-slider-row input:disabled { opacity: .5; cursor: default; }
.sa-mix { border-top: 1px solid #414141; padding-top: .75em; }
.sa-mix h3 { font-size: 1rem; margin: 0 0 .5em; }
.sa-pack { display: flex; align-items: center; gap: .5em; padding: .5em; background: rgba(255,255,255,.04); margin: .2em 0; border-radius: 3px; }
.sa-pack input { accent-color: var(--bng-orange-550, #f60); }
.sa-pack-count { margin-left: auto; color: #bbb; }
.sa-full { width: 100%; }
.sa-notice { background: rgba(255,145,30,.10); border-left: 2px solid var(--bng-orange-550, #f60); padding: .65em; color: #f2d2ac; font-size: .9rem; overflow-wrap: anywhere; }
.sa-helicopters { display: grid; grid-template-columns: repeat(3,minmax(0,1fr)); gap: .5em; }
.sa-heli-card, .sa-mode button { font: inherit; color: inherit; cursor: pointer; background: rgba(255,255,255,.06); border: 1px solid #555; border-radius: 4px; padding: .5em; min-width: 0; }
.sa-heli-card { display: flex; flex-direction: column; gap: .35em; align-items: center; text-align: center; }
.sa-heli-card img { width: 100%; aspect-ratio: 16/9; object-fit: contain; background: rgba(0,0,0,.25); }
.sa-heli-card small { color: #aaa; }
.sa-heli-card.selected, .sa-mode button.selected { border-color: var(--bng-orange-550, #f60); background: rgba(255,110,0,.17); }
.sa-heli-card:disabled, .sa-mode button:disabled { cursor: default; opacity: .65; }
.sa-mode { display: flex; gap: .5em; }
.sa-mode button { flex: 1; }

.sa-menu :deep(button:not(:disabled):hover), .sa-menu :deep(summary:hover) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }
.sa-menu :deep(button:not(:disabled):focus-visible), .sa-menu :deep(input:not(:disabled):focus-visible), .sa-menu :deep(summary:focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sa-menu :deep(input:not(:disabled):hover) { outline:1px solid var(--bng-orange-550,#f60); outline-offset:1px; }

.sa-menu :deep(button:not(:disabled).focus-visible), .sa-menu :deep(input:not(:disabled).focus-visible), .sa-menu :deep([bng-nav-item].focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sa-menu :deep(label:has(input:not(:disabled)):hover), .sa-menu :deep(label:has(input.focus-visible)) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }

.sa-section { border:1px solid #414141; border-radius:4px; margin-bottom:.5em; }
.sa-heading { width:100%; text-align:left; background:#30343b; color:inherit; font:inherit; font-weight:600; border:0; padding:.7em; cursor:pointer; }

/* Crossfire does not exclude disabled elements by default. Keep their layout,
   but remove them from native spatial navigation and hit testing. */
.sa-menu :deep([disabled]), .sa-menu :deep([disabled] *) { pointer-events: none !important; }
</style>
