<template>
  <div class="sa-menu" v-bng-scoped-nav="{type:'container'}">
    <header><strong>SAndreasNG Orbit Settings</strong><span class="badge" :class="{active: active === true}">{{ active === null ? 'Checking' : active ? 'Active' : 'Inactive' }}</span></header>
    <div class="toolbar"><BngInput class="search-input" v-model="search" label="Search settings" :show-external-button="false" @update:model-value="hovered=null; focused=null"/><BngButton :accent="ACCENTS.outlined" :disabled="busy || !ready" @click="reset">Reset to Defaults</BngButton></div>
    <div v-if="error" class="error" role="status">{{ error }}</div>
    <div v-if="ready" class="columns">
      <nav class="categories" v-bng-ui-nav-scroll>
        <button v-for="cat in categories" :key="cat" type="button" v-bng-on-ui-nav:ok.asMouse.focusRequired :class="{selected: category===cat}" @click="selectCategory(cat)"><span>{{ cat }}</span><small v-if="query">{{ matchCounts[cat] || 0 }}</small></button>
      </nav>
      <div class="settings" v-bng-ui-nav-scroll>
        <div v-for="field in visible" :key="field.key" class="setting-field" @mouseenter="hovered=field.key" @mouseleave="clearHover(field.key)" @focusin="focused=field.key" @focusout="clearFocus($event,field.key)">
          <ConfigNumber :label="settingTitle(field)" :value="values[field.key]" :original="field.default" :min="field.range.min" :max="field.range.max" :step="field.range.step" :disabled="busy" @change="v=>commit(field,v)" @reset="commit(field,field.default)"/>
        </div>
        <p v-if="!visible.length">No matching settings.</p>
      </div>
    </div>
    <p v-else-if="!error" class="loading">Loading camera settings...</p>
    <footer v-if="ready" class="options-info-panel">
      <template v-if="info">
        <div class="info-header"><span class="info-title">{{ settingTitle(info) }}</span></div>
        <div class="info-desc">{{ info.description }}</div>
      </template>
      <div v-else class="info-empty">Hover over a setting to see details.</div>
    </footer>
  </div>
</template>
<script setup>
import { computed, ref, onMounted, onUnmounted } from 'vue'
import { vBngOnUiNav, vBngScopedNav, vBngUiNavScroll } from '@/common/directives'
import { BngButton, BngInput, ACCENTS } from '@/common/components/base'
import ConfigNumber from '../sangcarconfig/ConfigNumber.vue'
import { request, call } from '../sangvehicles/luaRequest.js'
const fields=ref([]), values=ref({}), active=ref(null), ready=ref(false), busy=ref(false), error=ref('')
const category=ref('View Adjustment'), search=ref('')
const hovered=ref(null), focused=ref(null)
const categories=computed(()=>{const available=new Set(fields.value.map(f=>f.category));return ['View Adjustment','Camera Controls','Auto-Centering','Framing','Speed Effects'].filter(cat=>available.has(cat))})
function settingTitle(field){return field.key==='envTrafficOrbitCompleteHorizonRoll'?`${field.title}: ${['None','Only Aircraft','All'][values.value[field.key]]}`:field.title}
const query=computed(()=>search.value.trim().toLowerCase())
const matches=computed(()=>fields.value.filter(f=>(f.key!=='envTrafficOrbitMaximumCameraRoll'||values.value.envTrafficOrbitCompleteHorizonRoll!==2)&&(!query.value||[settingTitle(f),f.description,f.key,...(f.tags||[])].join(' ').toLowerCase().includes(query.value))))
const matchCounts=computed(()=>{const counts={};for(const f of matches.value)counts[f.category]=(counts[f.category]||0)+1;return counts})
const visible=computed(()=>matches.value.filter(f=>f.category===category.value))
const info=computed(()=>visible.value.find(f=>f.key===hovered.value)||visible.value.find(f=>f.key===focused.value))
function clearHover(key){if(hovered.value===key)hovered.value=null}
function clearFocus(event,key){if(!event.currentTarget.contains(event.relatedTarget)&&focused.value===key)focused.value=null}
function selectCategory(cat){category.value=cat;hovered.value=null;focused.value=null}
let mounted=false, timer, statusReading=false
const api='envTrafficOrbitCommands'
async function refresh(){
  if(busy.value)return
  busy.value=true;error.value=''
  try{
    const data=await request('(function() if not extensions.envTrafficOrbitCommands then extensions.load("envTrafficOrbitCommands") end; local c=extensions.envTrafficOrbitCommands; if c then return c.getVueSettings() end end)()')
    if(!data?.metadata||!data?.values)throw new Error('Orbit settings unavailable. Install the Orbit package.')
    if(!mounted)return
    fields.value=Object.values(data.metadata).sort((a,b)=>a.title.localeCompare(b.title));values.value=data.values;if(!categories.value.includes(category.value))category.value=categories.value[0]||'';ready.value=true
  }catch(e){if(mounted)error.value=e.message}finally{busy.value=false}
}
async function mutate(method,args){
  if(busy.value)return
  busy.value=true;error.value=''
  try{
    const result=await call(api,method,args)
    if(method==='resetDefaults' ? result?.ok!==true : result!==true)throw new Error('Camera settings could not be saved.')
  }catch(e){if(mounted)error.value=e.message}
  finally{
    const failure=error.value
    busy.value=false
    if(mounted){await refresh();if(failure)error.value=failure}
  }
}
function commit(field,raw){
  let value=raw
  if(field.settingType==='number'){
    if(raw===''||raw===null||!Number.isFinite(Number(raw)))return
    const {min,max,step}=field.range
    value=Math.min(max,Math.max(min,Number((min+Math.round((Number(raw)-min)/step)*step).toFixed(10))))
  }
  if(value!==values.value[field.key])mutate('setSetting',[field.key,value])
}
function reset(){mutate('resetDefaults',[])}
async function status(){
  if(!mounted||statusReading)return
  statusReading=true
  try{
    const result=await request('(function() if not core_camera then return false end; if core_camera.getActiveCamName(0)=="envTrafficOrbit" then return true end; if core_multiseat then for _,p in ipairs(core_multiseat.getJoinedPlayers()) do if p~=0 and core_camera.getContextIdForPlayer(p) and core_camera.getActiveCamName(p)=="envTrafficOrbit" then return true end end end; return false end)()')
    if(mounted)active.value=typeof result==='boolean'?result:null
  }catch(_){if(mounted)active.value=null}
  finally{statusReading=false;if(mounted)timer=setTimeout(status,1000)}
}
onMounted(()=>{mounted=true;refresh();status()})
onUnmounted(()=>{mounted=false;clearTimeout(timer)})
</script>
<style scoped>
.sa-menu { box-sizing: border-box; display: flex; flex-direction: column; width: 100%; height: 100%; min-height: 65vh; overflow: hidden; font-family: Overpass, sans-serif; color: #fff; background: var(--bng-off-black, rgba(15,15,15,.95)); border-radius: 6px; }
.sa-menu * { box-sizing: border-box; }
header { flex:0 0 auto; padding:.75em 1em; font-size:1.2em; font-weight:700; border-bottom:2px solid #dc731f; display:flex; align-items:center; justify-content:space-between; gap:.5em; }
.badge { background: rgba(255,255,255,.16); border-radius: 4px; color: #fff; font-size: .85rem; font-weight: 500; padding: .4em .65em; white-space: nowrap; }
.sa-menu :deep(button:not(:disabled):hover), .sa-menu :deep(summary:hover) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }
.sa-menu :deep(button:not(:disabled):focus-visible), .sa-menu :deep(input:not(:disabled):focus-visible), .sa-menu :deep(summary:focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sa-menu :deep(input:not(:disabled):hover) { outline:1px solid var(--bng-orange-550,#f60); outline-offset:1px; }
.sa-menu :deep(button:not(:disabled).focus-visible), .sa-menu :deep(input:not(:disabled).focus-visible), .sa-menu :deep([bng-nav-item].focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sa-menu :deep(label:has(input:not(:disabled)):hover), .sa-menu :deep(label:has(input.focus-visible)) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }
.sa-menu :deep([disabled]), .sa-menu :deep([disabled] *) { pointer-events: none !important; }

.badge.active { color:#a7dca4; }
.toolbar { flex:0 0 auto; padding:.65em .8em; display:flex; align-items:center; flex-wrap:wrap; gap:.5em; }
.search-input { flex:1; min-width:8em; }
.columns { display:grid; grid-template-columns:minmax(8rem,25%) minmax(0,1fr); gap:.5em; flex:1 1 0; min-height:0; padding:.35em .6em .7em; }
.categories,.settings { overflow-y:auto; min-height:0; min-width:0; }
.categories button { display:flex; align-items:center; justify-content:space-between; gap:.5em; width:100%; text-align:left; color:inherit; font:inherit; font-weight:600; border:0; background:#252525; cursor:pointer; padding:.7em; border-radius:3px; }
.categories button { margin-bottom:.4em; border:1px solid #555; }
.categories button.selected { border-color:var(--bng-orange-550,#f60); background:rgba(255,110,0,.17); }
.settings { display:flex; flex-direction:column; gap:.65em; padding:.25em .5em; }
.setting-field { flex:0 0 auto; min-width:0; }
small { font-size:.85em; color:#bcbcbc; }
.error { background:#422c1b; border-left:2px solid #e87928; padding:.5em; overflow-wrap:anywhere; }
.loading { padding:.7em; color:#bcbcbc; }
:disabled { opacity:.5; cursor:default; }
.options-info-panel { flex:0 0 auto; height:9.6em; overflow-y:auto; padding:.7em 1em; border-top:1px solid rgba(255,255,255,.1); background:rgba(0,0,0,.28); }
.info-header { display:flex; justify-content:space-between; align-items:baseline; gap:1em; margin-bottom:.25em; }
.info-title { font-weight:600; color:#fff; }
.info-empty { color:#bcbcbc; font-size:.85em; }
.info-desc { color:#ddd; font-size:.9em; white-space:pre-line; overflow-wrap:anywhere; }
</style>
