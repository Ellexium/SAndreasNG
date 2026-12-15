<template>
  <div class="sang-vehicles" v-bng-scoped-nav="{ type: 'container' }">
    <header><span>SAndreasNG Vehicle Manager</span><span v-if="snapshot?.enabled" class="vehicle-badge">{{ rows.length }} {{ rows.length === 1 ? 'Vehicle' : 'Vehicles' }}</span></header>
    <div v-if="error" class="notice top-notice" role="status">{{ error }}</div>
    <div v-if="!snapshot?.enabled" class="sang-body sang-note">{{ snapshot ? 'Vehicle management is unavailable in this context.' : 'Loading vehicles…' }}</div>
    <template v-else>
      <div class="sang-scroll" v-bng-ui-nav-scroll.force>
        <small v-if="!rows.length">No vehicles available.</small>
        <div class="tiles">
          <div v-for="(row, index) in rows" :key="row.key" class="tile" :class="{current: row.key === snapshot.currentKey, clickable: row.selectable && !locked}" @click="act('select',row)" @mouseenter="hover(row)" @mouseleave="clearHover(row)" @focusin="focusIn(row)" @focusout="focusOut($event,row)">
            <div class="identity"><BngIcon :type="row.key === snapshot.currentKey ? 'car' : 'night'" /><strong>{{ displayNames.get(row.key) }}</strong>
              <div v-if="row.selectable || row.pursuit" class="icon-actions" @click.stop>
                <div class="order-actions" v-if="rows.length > 1" @click.stop>
                  <BngButton :accent="ACCENTS.outlined" :disabled="locked || index === 0" aria-label="Move vehicle up" title="Move vehicle up" @click.stop="moveRow(row,-1)"><BngIcon type="arrowSmallUp" /></BngButton>
                  <BngButton :accent="ACCENTS.outlined" :disabled="locked || index === rows.length - 1" aria-label="Move vehicle down" title="Move vehicle down" @click.stop="moveRow(row,1)"><BngIcon type="arrowSmallDown" /></BngButton>
                </div>
                <BngButton v-if="row.selectable" :accent="ACCENTS.outlined" :disabled="locked" aria-label="Configure vehicle" title="Configure vehicle" @click.stop="act('configure',row)"><BngIcon type="cogOutline" /></BngButton>
                <BngButton :accent="ACCENTS.outlined" :disabled="locked" aria-label="Delete vehicle" title="Delete vehicle" @click.stop="act('delete',row)"><BngIcon type="trashBin2" /></BngButton>
                <BngButton v-if="row.selectable" class="steering" :class="{active: row.key === snapshot.currentKey}" :accent="ACCENTS.outlined" :disabled="locked || row.key === snapshot.currentKey" :aria-label="'Control ' + displayNames.get(row.key)" :title="row.key === snapshot.currentKey ? 'Currently controlled' : 'Control vehicle'" @click.stop="act('select',row)"><BngIcon type="steeringWheelSporty" /></BngButton>
              </div>
            </div>
            <div v-if="!row.selectable" class="status">Pursuit Manager / managed actor</div>
            <div v-if="row.selectable || row.pursuit" class="actions" :class="{'pursuit-actions': !row.selectable}" @click.stop>
              <BngButton v-if="row.selectable" :accent="ACCENTS.outlined" :disabled="locked" @click.stop="act('clone',row)">Clone</BngButton>
              <BngButton v-if="row.selectable" :accent="ACCENTS.outlined" :disabled="locked" @click.stop="act('respawn',row)">Reset</BngButton>
              <BngButton :accent="ACCENTS.outlined" :disabled="locked || (!row.pursuit && row.kind !== 'native' && row.kind !== 'car')" @click.stop="act('repair',row)">Repair</BngButton>
            </div>
          </div>
        </div>
      </div>
      <footer class="bulk"><BngButton :accent="ACCENTS.main" :disabled="locked" icon="vehicleFeatures01" @click="openSelector">Vehicle Selector</BngButton><BngButton :accent="ACCENTS.outlined" :disabled="!current || !current.selectable || manageableCount < 2 || locked" icon="removeListItem" @click="act('others', current)">Delete other vehicles</BngButton></footer>
    </template>
    <div v-if="error && !uncertain" class="sang-body"><BngButton :accent="ACCENTS.outlined" @click="refresh">Refresh</BngButton></div>
  </div>
</template>
<script setup>
import { computed, ref, onMounted, onUnmounted } from 'vue'
import { useBridge } from '@/bridge'
import { request } from './luaRequest.js'
import { BngButton, BngIcon, ACCENTS } from '@/common/components/base'
import { vBngScopedNav, vBngUiNavScroll } from '@/common/directives'
import { getUINavServiceInstance, UI_EVENTS } from '@/services/uiNav'
import { confirmPauseAction } from '@/modules/pause/confirmPauseAction.js'
const { lua, events } = useBridge()
const snapshot = ref(null), busy = ref(false), uncertain = ref(false), error = ref('')
const locked = computed(() => busy.value || uncertain.value || !snapshot.value?.manageable)
const arr = v => Array.isArray(v) ? v : Object.values(v || {})
const rows = computed(() => {
  const vehicles=[...arr(snapshot.value?.nativeRows).map(r=>({...r,kind:'native',key:`native:${r.id}`})),...arr(snapshot.value?.actors).map(r=>({...r,key:`gelua:${r.id}`}))]
  if(!snapshot.value?.order)return vehicles
  const remaining=new Map(vehicles.map(r=>[r.key,r])), ordered=[]
  for(const key of arr(snapshot.value.order)){
    if(remaining.has(key)){ordered.push(remaining.get(key));remaining.delete(key)}
  }
  return [...ordered,...remaining.values()]
})
const displayNames = computed(() => {
  const groups = new Map(), names = new Map()
  for (const row of rows.value) {
    const name = row.name
    if (!groups.has(name)) groups.set(name, [])
    groups.get(name).push(row.key)
  }
  for (const [name, keys] of groups) {
    keys.sort((a,b) => a.localeCompare(b, undefined, {numeric:true}))
    keys.forEach((key,index) => names.set(key, keys.length > 1 ? `${name} (${index+1})` : name))
  }
  return names
})
async function moveRow(row, direction){
  if(locked.value)return
  const order=rows.value.map(r=>r.key)
  const index=order.indexOf(row.key), target=index+direction
  if(index<0||target<0||target>=order.length)return
  ;[order[index],order[target]]=[order[target],order[index]]
  busy.value=true
  if(pending)dirty=true
  error.value=''
  try{
    const ok=await request(`extensions.envTraffic and extensions.envTraffic.setDedicatedVehicleOrder(${window.bngApi.serializeToLua(order)})`)
    if(ok!==true)throw new Error('Vehicle order was not saved')
    if(mounted&&snapshot.value){
      snapshot.value.order=order
    }
  }catch(e){if(mounted){error.value=String(e);refresh()}console.error('[SANGVehicles] reorder',e)}
  finally{busy.value=false;scheduleRefresh()}
}
function canAct(action,row){
  return !!row&&(row.selectable||(row.pursuit&&(action==='repair'||action==='delete')))
}
const manageableCount = computed(() => rows.value.filter(r => r.selectable).length)
const current = computed(() => rows.value.find(r=>r.key===snapshot.value?.currentKey))
let mounted=false, pending=false, dirty=false, scheduled=false
let hoveredKey=null, focusedKey=null, acknowledgedKey=null, highlightRevision=0
function scheduleRefresh(){
  if(!mounted||!dirty||scheduled||pending||busy.value)return
  scheduled=true
  Promise.resolve().then(()=>{scheduled=false;readRoster()})
}
function refresh(){
  if(!mounted)return
  dirty=true
  scheduleRefresh()
}
async function readRoster(){
  if(!mounted||!dirty||pending||busy.value)return
  dirty=false;pending=true
  try {
    const data=await request('extensions.envTraffic and extensions.envTraffic.getDedicatedVehicleRoster()')
    if(!mounted)return
    if(typeof data?.enabled!=='boolean')throw new Error('Invalid roster response')
    if(!dirty){
      snapshot.value=data
      reconcileHighlight(!!(hoveredKey||focusedKey))
    }
  } catch(e){if(mounted){snapshot.value=null;reconcileHighlight();error.value=String(e);console.error('[SANGVehicles] roster',e)}}
  finally {pending=false;scheduleRefresh()}
}
async function act(action,row){
  if(locked.value||!canAct(action,row)||(action==='select' && row.key===snapshot.value?.currentKey))return
  error.value=''
  busy.value=true
  if(pending)dirty=true
  let sent=false
  try{
    if(action==='delete'||action==='others'||action==='respawn'){
      const message=action==='respawn'?`Reset ${displayNames.value.get(row.key)} at its reset location?`:action==='delete'?`Delete ${displayNames.value.get(row.key)}?`:'Delete all other managed vehicles?'
      if(!await confirmPauseAction({label:action==='respawn'?'Reset':'Delete',confirmText:message,danger:action!=='respawn'}))return
    }
    if(!mounted||!snapshot.value?.manageable||!rows.value.some(r=>r.key===row.key && canAct(action,r)))return
    sent=true
    const result=await request(`extensions.envTraffic and extensions.envTraffic.pauseManageAction(${JSON.stringify(action)},${JSON.stringify(row.key)})`,15000)
    if(typeof result?.ok!=='boolean')throw new Error('Invalid action acknowledgement')
    if(!result.ok && result.reason!=='Spawn confirmation pending')error.value=result.reason||'Vehicle action failed'
  }catch(e){if(sent){uncertain.value=true;refresh()}error.value=sent?'Action outcome unknown. Reload UI before further actions.':String(e);console.error('[SANGVehicles] action',e)}
  finally{busy.value=false;scheduleRefresh()}
}
async function openSelector(){
  if(locked.value)return
  try{await lua.ui_vehicleSelector_general.openFromPause('pause.vehicleSelector')}
  catch(e){error.value=String(e);console.error('[SANGVehicles] selector',e)}
}
function reconcileHighlight(force=false){
  const live=key=>key && rows.value.some(r=>r.key===key)
  if(!live(hoveredKey))hoveredKey=null
  if(!live(focusedKey))focusedKey=null
  const key=mounted?(hoveredKey||focusedKey||''):''
  if(!force && acknowledgedKey===key)return
  const revision=++highlightRevision
  acknowledgedKey=null
  try {
    window.bngApi.engineLua(`extensions.envTraffic and extensions.envTraffic.setDedicatedVehicleHighlight(${JSON.stringify(key)})`, ok=>{
      if(revision===highlightRevision)acknowledgedKey=ok===true?key:null
    })
  }catch(e){console.warn('[SANGVehicles] highlight',e)}
}
function hover(row){hoveredKey=row.key;reconcileHighlight()}
function clearHover(row){if(hoveredKey===row.key){hoveredKey=null;reconcileHighlight()}}
function focusIn(row){focusedKey=row.key;reconcileHighlight()}
function focusOut(e,row){if(focusedKey===row.key&&!e.currentTarget.contains(e.relatedTarget)){focusedKey=null;reconcileHighlight()}}
onMounted(()=>{mounted=true;getUINavServiceInstance().setFilteredEvents([UI_EVENTS.rotate_h_cam,UI_EVENTS.rotate_v_cam]);events.on('EnvTrafficManageRosterChanged',refresh);refresh()})
onUnmounted(()=>{mounted=false;getUINavServiceInstance().clearFilteredEvents();events.off('EnvTrafficManageRosterChanged',refresh);hoveredKey=null;focusedKey=null;reconcileHighlight(true)})
</script>
<style scoped>
.sang-vehicles { box-sizing:border-box; width:100%; height:100%; min-height:65vh; background:var(--bng-off-black,rgba(15,15,15,.95)); font-family:Overpass,sans-serif; color:white; border-radius:.35em; display:flex; flex-direction:column; overflow:hidden; }
.sang-vehicles * { box-sizing:border-box; }
.sang-vehicles header { flex:0 0 auto; padding:.75em 1em; font-size:1.2em; font-weight:700; border-bottom:2px solid #dc731f; display:flex; align-items:center; justify-content:space-between; gap:.5em; }
.vehicle-badge { background:rgba(255,255,255,.16); border-radius:4px; color:#fff; font-size:.85rem; font-weight:500; padding:.4em .65em; white-space:nowrap; }
footer.bulk { flex:0 0 auto; padding:.75em 1em; border-top:1px solid #414141; }
.sang-scroll { flex:1 1 0; min-height:0; overflow-y:auto; padding:.35em .6em .7em; }
.sang-body { padding:.7em; display:flex; flex-direction:column; gap:.75em; }
.sang-note, small, .status { color:#bcbcbc; font-size:.85em; overflow-wrap:anywhere; }
.bulk, .actions { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:.5em; }
.actions { grid-template-columns:repeat(3,minmax(0,1fr)); }
.actions.pursuit-actions { grid-template-columns:minmax(0,1fr); }
.bulk > *, .actions > * { min-width:0; max-width:none; margin:0; width:100%; }
.tiles { display:flex; flex-direction:column; gap:.5em; }
.tile { display:flex; flex-direction:column; gap:.5em; padding:.55em; background:#252525; border:1px solid transparent; border-radius:3px; min-width:0; }
.tile.clickable { cursor:pointer; }
.tile.current { background-image:linear-gradient(-120deg, rgba(var(--bng-orange-500-rgb, 255,102,0), .44), rgba(var(--bng-cool-gray-900-rgb, 25,25,25), .98)); background-size:120% 120%; background-position:center; }
.tile.clickable:hover, .tile:focus-within { background-color:var(--bng-cool-gray-800,#383838); }
.tile.current.clickable:hover, .tile.current:focus-within { background-image:linear-gradient(-120deg, rgba(var(--bng-orange-500-rgb,255,102,0), .58), rgba(var(--bng-cool-gray-800-rgb,55,55,55), .98)); }
.identity { display:flex; align-items:center; gap:.5em; }
.identity strong { flex:1; overflow-wrap:anywhere; }
.icon-actions { display:flex; gap:.25em; flex:0 0 auto; }
.icon-actions > * { flex:0 0 auto; min-width:0; margin:0; padding:.35em; }
.order-actions { display:none; gap:.25em; flex:0 0 auto; }
.tile:hover .order-actions, .tile:focus-within .order-actions { display:flex; }
.order-actions > * { flex:0 0 auto; min-width:0; margin:0; padding:.35em; }
.identity .steering.active { color:var(--bng-orange-400,#f90); opacity:1; }
.notice { background:#422c1b; border-left:2px solid #e87928; padding:.5em; overflow-wrap:anywhere; }
.top-notice { margin:.65em .8em 0; }
:disabled { opacity:.5; cursor:default; }
.sang-vehicles :deep(button:not(:disabled):hover) { box-shadow:inset 0 0 0 1px var(--bng-orange-550,#f60); }
.sang-vehicles :deep(button:not(:disabled):focus-visible), .sang-vehicles :deep(button:not(:disabled).focus-visible), .sang-vehicles :deep([bng-nav-item].focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sang-vehicles :deep([disabled]), .sang-vehicles :deep([disabled] *) { pointer-events:none!important; }
</style>
