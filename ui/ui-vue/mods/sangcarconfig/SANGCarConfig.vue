<template>
  <div ref="configRoot" class="sang-config" v-bng-scoped-nav="{ type: 'container' }" data-sang-car-config @click.capture="cancelConfirmationOutside" @focusin="cancelConfirmationOutside" @input.capture="cancelConfirmation" @change.capture="cancelConfirmation" :data-sang-car-config-ready="pageReady ? '' : null">
    <header><span>SAndreasNG Vehicle Configuration</span><span v-if="state?.split && state.available" class="player-badge">Player {{ state.player + 1 }}</span></header>
    <div v-if="state?.split && !state.available" class="sang-body">
      <template v-if="arr(state.players).length">
        <div class="config-select-field">Which player's vehicle do you want to customize?
          <ConfigDropdown label="Target player" :model-value="targetPlayer" :options="arr(state.players)" :disabled="locked" @update:model-value="v=>targetPlayer=v" />
        </div>
        <BngButton :accent="ACCENTS.main" :disabled="locked || targetPlayer === null || arr(state.players).find(p=>p.id===targetPlayer)?.actor === 'unavailable'" @click="confirmPlayer">Customize</BngButton>
      </template>
      <small v-else>No joined players available.</small>
      <div v-if="notice" class="notice" role="status">{{ notice }}</div>
    </div>
    <div v-else-if="!state?.available" class="sang-body sang-note">{{ state ? 'Select a vehicle to customize.' : 'Loading current vehicle...' }}<div v-if="notice" class="notice">{{ notice }}</div></div>
    <template v-else>
      <div class="toolbar">
        <strong>{{ state.name || state.model }}</strong>
        <div v-if="!state.native" class="row">
          <BngButton :accent="ACCENTS.outlined" :disabled="locked || !state.history?.canUndo" @click="action('undo')">↶ Undo</BngButton>
          <BngButton :accent="ACCENTS.outlined" :disabled="locked || !state.history?.canRedo" @click="action('redo')">↷ Redo</BngButton>
        </div>
        <small v-if="state.history?.lastAction">{{ state.history.lastAction }}</small>
        <div v-if="notice" class="notice" role="status">{{ notice }}</div>
      </div>
      <div class="sang-scroll" v-bng-ui-nav-scroll.force>
        <BngButton v-if="state.native" :accent="ACCENTS.main" :disabled="locked" @click="action('openNativeConfig')">Open Vehicle Configuration</BngButton>
        <small v-if="!visibleSections.length">No editable handling or paint available for this vehicle.</small>
        <section v-for="entry in visibleSections" :key="entry.id" class="sang-section">
          <button v-bng-on-ui-nav:ok.asMouse.focusRequired class="section-heading" type="button" :aria-expanded="section === entry.id" @click="selectSection(entry.id)">{{ section === entry.id ? '▾' : '▸' }} {{ entry.label }}</button>
          <div v-if="section === entry.id && state.section === entry.id" :key="state.actor + ':' + entry.id" class="sang-body">
            <template v-if="entry.id === 'paint' && state.paint">
              <template v-if="arr(state.paint.paintSlots).length">
                <div v-if="state.native" class="config-select-field">Body paint slot<ConfigDropdown label="Body paint slot" :model-value="activeColorSlot" :options="arr(state.paint.paintSlots).map(id=>({id,label:colorLabels[id-1]}))" :disabled="locked" @update:model-value="v=>colorSlot=v" /></div>
                <ConfigNumber v-for="field in finishFields" :label="field.label" :key="activeColorSlot + field.id" :value="parameterValue(field.id,(state.native ? state.paint.finishes[activeColorSlot-1] : state.paint.finish)[field.id])" :original="(state.native ? state.paint.originalFinishes[activeColorSlot-1] : state.paint.originalFinish)[field.id]" :min="0" :max="1" :step=".01" :disabled="sliderLocked" @change="value => scalarAction(field.id,value,'paintFinish',{id:field.id,value,slot:activeColorSlot})" @reset="scalarAction(field.id,(state.native ? state.paint.originalFinishes[activeColorSlot-1] : state.paint.originalFinish)[field.id],'resetPaintFinish',{id:field.id,slot:activeColorSlot})" />
              </template>
              <div class="config-select-field" v-if="arr(state.paint.paintJobs).length">Paintjob
                <ConfigDropdown label="Paintjob" :model-value="state.paint.paintJob ?? ''" :options="withNone(state.paint.paintJobs,'None (Original)')" :disabled="locked" @update:model-value="v=>action('paintjob',{value:v})" />
              </div>
              <small v-if="!arr(state.paint.paintSlots).length && !arr(state.paint.paintJobs).length">No modification available for this vehicle</small>
            </template>
            <template v-if="entry.id === 'cosmetics' && state.upgrades">
              <template v-if="state.plate">
                <h3>License Plate</h3>
                <BngInput label="License plate text" v-model="plateText" :maxlength="state.plate.maxLength" :disabled="locked" :show-external-button="false" @blur="commitPlate" @enter="commitPlate" />
                <BngButton v-if="plateDesigns === null" :accent="ACCENTS.outlined" :disabled="locked" @click="loadPlates">Choose plate design</BngButton>
                <div class="config-select-field" v-else>Design<ConfigDropdown label="Design" :model-value="state.plate.design" :options="plateOptions" :disabled="locked" @update:model-value="v=>action('plate',{id:'design',value:v})" /></div>
              </template>
              <template v-if="arr(state.extras?.choices).length">
                <h3>GTA Extras</h3><ConfigDropdown label="GTA Extras" :model-value="state.extras.selected" :options="arr(state.extras.choices).map(p=>({id:p.key,label:p.label}))" :disabled="locked" @update:model-value="v=>action('extras',{value:v})" />
              </template>
              <h3>Upgrades</h3>
              <label class="check"><input type="checkbox" :checked="state.upgrades.allowAll" :disabled="locked" @change="action('allowAll',{value:$event.target.checked})" /> Allow All Upgrades</label>
              <div class="config-select-field" v-for="group in upgradeGroups" :key="group.name">{{ group.label }}
                <ConfigDropdown :label="group.label" :model-value="state.upgrades.installed?.[group.name] || ''" :options="withNone(group.options, 'Stock / None')" :display-label="group.selectedLabel" :disabled="locked" @update:model-value="v=>action('upgrade',{id:group.name,value:v})" />
                <div class="part-card">
                  <div class="row wrap">
                    <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :aria-label="'Previous '+group.label" :disabled="locked || (!group.options.length && !state.upgrades.installed?.[group.name])" @click="cycleChoice('upgrade',group.name,state.upgrades.installed?.[group.name] || '',group.options,-1)">‹</button>
                    <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :aria-label="'Next '+group.label" :disabled="locked || (!group.options.length && !state.upgrades.installed?.[group.name])" @click="cycleChoice('upgrade',group.name,state.upgrades.installed?.[group.name] || '',group.options,1)">›</button>
                    <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :aria-label="'Adjust '+group.label" :disabled="locked || !group.adjustPart" @click="openPart(group.adjustPart)">Adjust</button>
                  </div>
                </div>
              </div>
              <small v-if="state.upgrades.allowAll && upgradeGroups.some(g=>g.unsupported)">* not natively supported. Will likely need configuration in Cosmetics Adjustment.</small>
              <small v-if="!upgradeGroups.length">No compatible exported upgrades.</small>
            </template>
            <template v-if="entry.id === 'wheels' && state.wheels">
              <div class="config-select-field">Source<ConfigDropdown label="Wheel source" :model-value="wheelSource" :options="stringOptions(wheelSources)" :disabled="locked" @update:model-value="v=>{wheelSource=v;normalizeWheelFilters()}" /></div>
              <div class="config-select-field" v-if="wheelSource === 'Other SAndreasNG Vehicles' && wheelPacks.length > 1">Vehicle pack<ConfigDropdown label="Vehicle pack" :model-value="wheelPack" :options="wheelPacks" :disabled="locked" @update:model-value="v=>{wheelPack=v;normalizeWheelFilters()}" /></div>
              <div class="config-select-field" v-if="wheelSource === 'Other SAndreasNG Vehicles'">Vehicle category<ConfigDropdown label="Vehicle category" :model-value="wheelCategory" :options="stringOptions(['All',...wheelCategories])" :disabled="locked" @update:model-value="v=>wheelCategory=v" /></div>
              <div class="config-select-field" v-for="slot in arr(state.wheels.slots)" :key="slot.id">{{ slot.label }}
                <ConfigDropdown :label="slot.label" :model-value="slot.selected" :options="withNone(wheelChoices(slot),'Stock')" :display-label="wheelOptions.find(p=>p.id===slot.selected)?.label || 'Stock'" :disabled="locked" @update:model-value="v=>action('wheel',{id:slot.id,value:v})" />
                <div class="part-card"><div class="row wrap">
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :aria-label="'Previous '+slot.label" :disabled="locked || !wheelChoices(slot).length" @click="cycleChoice('wheel',slot.id,slot.selected,wheelChoices(slot),-1)">‹</button>
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :aria-label="'Next '+slot.label" :disabled="locked || !wheelChoices(slot).length" @click="cycleChoice('wheel',slot.id,slot.selected,wheelChoices(slot),1)">›</button>
                </div></div>
              </div>
            </template>
            <template v-if="entry.id === 'other'">
              <div class="config-select-field">Source<ConfigDropdown label="Donor source" :model-value="donorSource" :options="[{id:'donors',label:'Other SAndreasNG Vehicles'},{id:'upgradeCategories',label:'Upgrade Parts'}]" :disabled="locked || donorLoading" @update:model-value="changeDonorSource" /></div>
              <template v-if="donorSource === 'donors'">
                <div class="config-select-field" v-if="donorPacks.length > 1">Vehicle pack<ConfigDropdown label="Donor pack" :model-value="donorPack" :options="donorPacks" :disabled="locked || donorLoading" @update:model-value="v=>{donorPack=v;refreshDonorVehicles()}" /></div>
                <div class="config-select-field">Vehicle category<ConfigDropdown label="Donor category" :model-value="donorCategory" :options="stringOptions(donorCategories)" :disabled="locked || donorLoading" @update:model-value="v=>{donorCategory=v;refreshDonorVehicles()}" /></div>
                <div class="config-select-field">Vehicle<ConfigDropdown label="Donor vehicle" :model-value="donorKey" :options="filteredDonors" :disabled="locked || donorLoading" @update:model-value="v=>{donorKey=v;loadDonorParts()}" /></div>
              </template>
              <div class="config-select-field" v-if="donorSource === 'upgradeCategories'">Upgrade category<ConfigDropdown label="Upgrade category" :model-value="donorKey" :options="donorOptions" :disabled="locked || donorLoading" @update:model-value="v=>{donorKey=v;loadDonorParts()}" /></div>
              <template v-if="donorKey">
                <div class="config-select-field">Part<ConfigDropdown label="Donor part" :model-value="donorPart" :options="donorParts" :disabled="locked || donorLoading" @update:model-value="v=>donorPart=v" /></div>
                <BngButton :accent="ACCENTS.outlined" :disabled="locked || donorLoading || !donorPart" @click="action(donorSource === 'donors' ? 'addDonor' : 'addUpgrade',{id:donorKey,value:donorPart})">Add Custom Part</BngButton>
              </template>
              <div v-for="p in arr(state.other)" :key="p.id" class="part-card">
                <strong>{{ p.label }}</strong><div class="row wrap">
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :disabled="locked" @click="openPart(p.id)">Adjust</button>
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :disabled="locked" @click="action('duplicateOther',{id:p.id})">Duplicate</button>
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired v-if="p.variantCount > 1" type="button" :disabled="locked" @click="action('cycleOther',{id:p.id,value:-1})">‹</button>
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired v-if="p.variantCount > 1" type="button" :disabled="locked" @click="action('cycleOther',{id:p.id,value:1})">›</button>
                  <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :disabled="locked" @click="action('deleteOther',{id:p.id})">Delete</button>
                </div>
              </div>
            </template>
            <template v-if="entry.id === 'color' && state.paint && arr(state.paint.paintSlots).length">
              <div class="config-select-field">Body paint slot<ConfigDropdown label="Body paint slot" :model-value="activeColorSlot" :options="arr(state.paint.paintSlots).map(id=>({id,label:colorLabels[id-1]}))" :disabled="locked" @update:model-value="v=>colorSlot=v" /></div>
              <ConfigColor v-if="activeColorSlot" :key="activeColorSlot" :value="state.paint.colors[activeColorSlot-1]" :original="state.paint.originalColors[activeColorSlot-1]" :disabled="locked" @change="v=>action('paintColor',{slot:activeColorSlot,value:v})" />
            </template>
            <small v-if="entry.id === 'color' && !arr(state.paint?.paintSlots).length">No modification available for this vehicle</small>
            <template v-if="entry.id === 'handling' && state.handling">
              <div v-for="group in arr(state.groups)" :key="group" class="group">
                <h3>{{ group }}</h3>
                <div class="config-select-field" v-if="group === 'Transmission'" @mouseenter="hoveredHandling='driveType'" @mouseleave="hoveredHandling=null">Drivetrain<ConfigDropdown label="Drivetrain" :model-value="state.handling.driveType" :options="arr(state.drives)" :disabled="locked" @update:model-value="v=>action('handling',{id:'driveType',value:v})" /></div>
                <ConfigNumber v-for="f in arr(state.fields).filter(f=>f.group===group)" :key="f.id" :label="f.label" @mouseenter="hoveredHandling=f.id" @mouseleave="hoveredHandling=null" :value="parameterValue(f.id,state.handling.values[f.id])" :original="state.handling.original[f.id]" :min="f.min" :max="f.max" :step="10 ** -f.decimals" :disabled="sliderLocked" @change="value => scalarAction(f.id,value,'handling',{id:f.id,value})" @reset="scalarAction(f.id,state.handling.original[f.id],'resetHandlingField',{id:f.id})" />
              </div>
              <BngButton :accent="ACCENTS.outlined" :disabled="locked" @click="action('resetHandling')">Restore original handling</BngButton>
            </template>
            <template v-if="entry.id === 'adjustment'">
              <div class="config-select-field">Part<ConfigDropdown label="Part" :model-value="state.part || ''" :options="arr(state.parts).map(p=>({id:p.id,label:p.group+' / '+p.label}))" :disabled="locked" @update:model-value="choosePart" /></div>
              <template v-if="state.adjustment" :key="state.part">
                <small v-if="state.adjustment.detached">Repair this detached part before editing.</small>
                <template v-else-if="state.adjustment.glassTint">
                  <h3>Glass tint color</h3><ConfigColor :value="state.adjustment.color" :original="[255,255,255]" :disabled="locked" @change="v=>adjust('glassColor',v)" />
                  <ConfigNumber label="Tint darkness" :value="parameterValue('glassDarkness',state.adjustment.darkness * 100)" :original="0" :min="0" :max="100" :step="1" :disabled="sliderLocked" @change="v=>scalarAction('glassDarkness',v,'adjust',{part:state.part,id:'glassDarkness',value:v/100})" @reset="scalarAction('glassDarkness',0,'resetAdjustmentField',{part:state.part,id:'glassDarkness'})" />
                </template>
                <template v-else>
                  <label class="check"><input type="checkbox" :checked="!state.adjustment.hidden" :disabled="locked" @change="adjust('hidden',!$event.target.checked)" /> Visible</label>
                  <div class="config-select-field" v-if="arr(state.adjustment.attachments).length">Attached to<ConfigDropdown label="Attached to" :model-value="state.adjustment.attachment" :options="arr(state.adjustment.attachments)" :disabled="locked" @update:model-value="v=>adjust('attachment',v)" /></div>
                  <label v-if="state.adjustment.licensePlate" class="check"><input type="checkbox" :checked="state.adjustment.swing" :disabled="locked" @change="adjust('swing',$event.target.checked)" /> Swing under gravity</label>
                  <template v-if="!state.adjustment.hidden">
                    <div v-if="state.gizmoMode" class="group">
                      <h3>3D Gizmo</h3>
                      <div class="row wrap"><BngButton v-for="mode in ['Move','Rotate','Scale']" :key="mode" :accent="state.gizmoMode===mode ? ACCENTS.main : ACCENTS.outlined" :disabled="locked" @click="action('gizmoMode',{part:state.part,value:mode})">{{ mode }}</BngButton></div>
                      <small>Drag the world-space handles to adjust the selected part.</small>
                    </div>
                    <template v-else-if="state.numericTransforms"><div v-for="f in transformFields" :key="f.id" class="group">
                      <h3>{{ f.label }}</h3>
                      <ConfigNumber v-for="(axis,i) in axes" :key="axis" :label="axis" :value="state.adjustment[f.id][i]" :original="state.adjustment.defaults[f.id][i]" :min="f.id==='position' && state.adjustment.licensePlate ? -40 : f.min" :max="f.id==='position' && state.adjustment.licensePlate ? 40 : f.max" :step="f.step" :disabled="locked" number-only @change="v=>adjust(f.id,v,{axis:i+1})" @reset="resetAdjustment(f.id,{axis:i+1})" />
                    </div>
                    </template>
                    <label v-if="state.adjustment.mirrorSupported && !state.adjustment.bodyPart" class="check"><input type="checkbox" :checked="state.adjustment.mirrored" :disabled="locked" @change="adjust('mirror',$event.target.checked)" /> Mirrored counterpart</label>
                    <label v-if="state.adjustment.mirrored && state.adjustment.smartMirrorSupported" class="check"><input type="checkbox" :checked="state.adjustment.smartMirror" :disabled="locked" @change="adjust('smartMirror',$event.target.checked)" /> Smart mirroring</label>
                    <template v-if="arr(state.adjustment.paintSlots).length">
                      <label class="check"><input type="checkbox" :checked="state.adjustment.customPaint" :disabled="locked" @change="adjust('customPaint',$event.target.checked)" /> Paint this part differently</label>
                      <template v-if="state.adjustment.customPaint">
                        <template v-for="slot in arr(state.adjustment.paintSlots)" :key="slot"><h3>{{ colorLabels[slot-1] }} color</h3><ConfigColor :value="state.adjustment.colors[slot-1]" :original="state.adjustment.inheritedColors[slot-1]" :disabled="locked" @change="v=>adjust('color',v,{slot})" /></template>
                        <ConfigNumber v-for="f in finishFields" :key="f.id" :label="f.label" :value="parameterValue(f.id,state.adjustment.finish?.[f.id] ?? state.adjustment.inheritedFinish[f.id])" :original="state.adjustment.inheritedFinish[f.id]" :min="0" :max="1" :step=".01" :disabled="sliderLocked" @change="v=>scalarAction(f.id,v,'adjust',{part:state.part,id:'finish',key:f.id,value:v})" @reset="scalarAction(f.id,state.adjustment.inheritedFinish[f.id],'resetAdjustmentField',{part:state.part,id:'finish',key:f.id})" />
                      </template>
                    </template>
                    <label v-if="state.adjustment.paintJobSupported" class="check"><input type="checkbox" :checked="state.adjustment.paintJobEnabled" :disabled="locked" @change="adjust('paintJob',$event.target.checked)" /> Affected by paintjobs</label>
                  </template>
                </template>
                <BngButton :accent="ACCENTS.outlined" :disabled="locked || state.adjustment.detached" @click="adjust('reset',true)">Reset selected part to original</BngButton>
              </template>
              <small v-else>No modeled cosmetic or body components available.</small>
            </template>
            <template v-if="entry.id === 'saved'">
              <BngInput label="Configuration name" v-model="configName" maxlength="64" :disabled="locked" :show-external-button="false" />
              <div class="config-save-row">
                <template v-if="confirmation?.action === 'save'">
                  <BngButton data-config-confirm :accent="ACCENTS.main" :disabled="locked" @click="confirmConfig">Confirm</BngButton>
                  <BngButton data-config-confirm :accent="ACCENTS.outlined" @click="cancelConfirmation">Cancel</BngButton>
                </template>
                <BngButton v-else :accent="ACCENTS.main" :disabled="locked || !configName.trim()" @click="saveConfig">{{ overwriteConfig ? 'Overwrite Config' : 'Save Config' }}</BngButton>
              </div>
              <div v-for="name in arr(state.configs)" :key="name" class="part-card"><strong>{{ name }}</strong><div class="row" v-if="confirmation?.action === 'deleteConfig' && confirmation.name === name"><button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" data-config-confirm :disabled="locked" @click="confirmConfig">Confirm Delete?</button><button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" data-config-confirm @click="cancelConfirmation">Cancel</button></div><div class="row" v-else><button v-bng-on-ui-nav:ok.asMouse.focusRequired :disabled="locked" @click="loadConfig(name)">Load config</button><button v-bng-on-ui-nav:ok.asMouse.focusRequired :disabled="locked" @click="deleteConfig(name)">Delete</button></div></div>
              <small v-if="state.configError">{{ state.configError }}</small><small v-else-if="!arr(state.configs).length">No saved configurations for this model.</small>
            </template>
          </div>
        </section>
        <div v-if="reading && state.section !== section" class="sang-note sang-body">Loading section...</div>
      </div>
      <div v-if="section === 'handling' && state.sections.handling" class="options-info-panel">
        <template v-if="handlingInfo">
          <div class="info-header">
            <span class="info-title">{{ handlingInfo.label }}</span>
            <span v-if="handlingInfo.default !== undefined" class="info-default">Default: {{ handlingInfo.default }}</span>
          </div>
          <div v-if="handlingInfo.tooltip" class="info-desc">{{ handlingInfo.tooltip }}</div>
        </template>
        <div v-else class="info-empty">Hover over a setting to see details.</div>
      </div>
    </template>
  </div>
</template>
<script setup>
import { call as callLua } from '../sangvehicles/luaRequest.js'
import { vBngOnUiNav, vBngScopedNav, vBngUiNavScroll } from '@/common/directives'
import { computed, ref, nextTick, onMounted, onUnmounted } from 'vue'
import { getUINavServiceInstance, UI_EVENTS } from '@/services/uiNav'
import { BngButton, BngInput, ACCENTS } from '@/common/components/base'
import ConfigNumber from './ConfigNumber.vue'
import ConfigDropdown from './ConfigDropdown.vue'
import ConfigColor from './ConfigColor.vue'
const sections = [{id:'color',label:'Color'},{id:'paint',label:'Paint Configuration'},{id:'cosmetics',label:'Cosmetics'},{id:'handling',label:'Handling'},{id:'wheels',label:'Wheel Configuration'},{id:'other',label:'Other Cosmetics'},{id:'adjustment',label:'Cosmetics Adjustment'},{id:'saved',label:'Saved Vehicle Configurations'}]
const finishFields = [{id:'metallicFactor',label:'Metallic'},{id:'roughnessFactor',label:'Roughness'},{id:'clearCoatFactor',label:'Clear coat'},{id:'clearCoatRoughnessFactor',label:'Clear coat roughness'}]
const transformFields = [{id:'position',label:'Position (m)',min:-20,max:20,step:.001},{id:'rotation',label:'Rotation (degrees)',min:-360,max:360,step:.1},{id:'scale',label:'Scale',min:.05,max:10,step:.001}]
const axes = ['X','Y','Z'], colorLabels=['Primary','Secondary','Tertiary','Quaternary']
const state=ref(null), section=ref('saved'), part=ref(''), notice=ref(''), reading=ref(false), busy=ref(false), uncertain=ref(false)
const visibleSections=computed(()=>sections.filter(entry=>state.value?.sections?.[entry.id]))
const hoveredHandling=ref(null)
const handlingInfo=computed(()=>{
  const current=state.value, id=hoveredHandling.value
  if(!id||section.value!=='handling'||current?.section!=='handling'||!current.handling)return null
  if(id==='driveType')return {label:'Drivetrain',tooltip:current.drivetrainTooltip,default:arr(current.drives).find(d=>d.id===current.handling.originalDriveType)?.label}
  const field=arr(current.fields).find(f=>f.id===id)
  return field?{label:field.label,tooltip:field.tooltip,default:current.handling.original[id]}:null
})
const lightweight=ref(false), parameterBlocked=ref(false)
const sliderLocked=computed(()=>uncertain.value || parameterBlocked.value || (!lightweight.value && (reading.value || busy.value)))
const pendingValues=ref(new Map())
function parameterValue(key,value){return pendingValues.value.get(key)??value}
const locked=computed(()=>reading.value || busy.value || uncertain.value || lightweight.value)
const plateDesigns=ref(null), wheelSource=ref('Other SAndreasNG Vehicles'), wheelPack=ref('vanilla'), wheelCategory=ref('Sports & Super')
const confirmation=ref(null), plateText=ref(''), colorSlot=ref(1)
let settled=false
const donorSource=ref('donors'), donorOptions=ref([]), donorPack=ref('vanilla'), donorCategory=ref('Tuners'), donorKey=ref(''), donorParts=ref([]), donorPart=ref(''), configName=ref('')
const donorPacks=ref([]), donorLoading=ref(false), pageReady=ref(false), targetPlayer=ref(null)
let donorActor, donorRequest=0, donorSelections={}, confirmed=false, launchTarget=null
let mounted=false, dirty=false, sessionDirty=true, revision=0, catalogRequest=0, scheduled=false
const overwriteConfig=computed(()=>arr(state.value?.configs).includes(configName.value))
const configRoot=ref(null)
let pointerLayout=null, pointerOnMenu=true, sentPointer=null, pointerBootstrap=false
let sentKeyboard=null, sentHistory=null, focusPending=false
function gizmoModeChanged(mode){
  if(mounted&&section.value==='adjustment'&&state.value?.gizmoMode){state.value.gizmoMode=mode;if(reading.value)invalidate()}
}
function historyShortcut(name){
  cancelConfirmation()
  if((name==='undo'&&state.value?.history?.canUndo)||(name==='redo'&&state.value?.history?.canRedo))action(name)
}
function syncGizmoKeyboard(){
  const editable=!!state.value?.available&&!state.value.native
  const blocked=editable&&!!document.activeElement?.closest('input,textarea,select,[contenteditable]:not([contenteditable="false"])')
  const history=editable&&!blocked
  if(sentHistory!==history){sentHistory=history;window.bngApi.engineLua(`if extensions.envTraffic then extensions.envTraffic.setCarConfigHistoryKeyboard(${history}) end`)}
  if(section.value==='adjustment'&&state.value?.gizmoMode){
    if(sentKeyboard!==blocked){sentKeyboard=blocked;window.bngApi.engineLua(`if extensions.envTraffic then extensions.envTraffic.setCarConfigGizmoKeyboard(${blocked}) end`)}
  }else sentKeyboard=null
}
function gizmoFocusChanged(){
  if(focusPending)return
  focusPending=true
  queueMicrotask(()=>{focusPending=false;if(mounted)syncGizmoKeyboard()})
}
function setGizmoPointer(blocked){
  pointerOnMenu=blocked
  if(sentPointer===blocked)return
  sentPointer=blocked
  window.bngApi.engineLua(`if extensions.envTraffic then extensions.envTraffic.setCarConfigGizmoPointer(${blocked}) end`)
}
function stopPointerBootstrap(){
  if(!pointerBootstrap)return
  pointerBootstrap=false
  document.removeEventListener('pointermove',resolvePointer,true)
  document.removeEventListener('pointerdown',resolvePointer,true)
}
function resolvePointer(event){
  stopPointerBootstrap()
  setGizmoPointer(pointerLayout.contains(event.target))
}
function menuEnter(){stopPointerBootstrap();setGizmoPointer(true)}
function menuLeave(){stopPointerBootstrap();setGizmoPointer(false)}
function stopGizmoPointer(){
  stopPointerBootstrap()
  if(pointerLayout){
    pointerLayout.removeEventListener('pointerenter',menuEnter)
    pointerLayout.removeEventListener('pointerleave',menuLeave)
    pointerLayout=null
  }
  sentPointer=null
}
function syncGizmoPointer(){
  if(!mounted||!state.value?.gizmoMode){stopGizmoPointer();return}
  if(!pointerLayout){
    pointerLayout=configRoot.value?.closest('.pause-layout')
    if(!pointerLayout)return
    pointerLayout.addEventListener('pointerenter',menuEnter)
    pointerLayout.addEventListener('pointerleave',menuLeave)
    // Replacing hovered content can temporarily clear Chromium's hover chain.
    // Block conservatively until the first real pointer event resolves that case.
    const hovered=document.querySelector(':hover')
    pointerOnMenu=!hovered||pointerLayout.matches(':hover')
    if(!hovered){
      pointerBootstrap=true
      document.addEventListener('pointermove',resolvePointer,true)
      document.addEventListener('pointerdown',resolvePointer,true)
    }
  }
  if(sentPointer===null)setGizmoPointer(pointerOnMenu)
}
const arr=v=>Array.isArray(v)?v:[]
const stringOptions=values=>arr(values).map(id=>({id,label:id}))
const withNone=(values,label)=>[{id:'',label},...arr(values)]
const activeColorSlot=computed(()=>{const slots=arr(state.value?.paint?.paintSlots);return slots.includes(colorSlot.value)?colorSlot.value:slots[0]})
const plateOptions=computed(()=>{const rows=arr(plateDesigns.value).map(p=>({id:p.path,label:p.label}));const id=state.value?.plate?.design;return rows.some(p=>p.id===id)?rows:[{id,label:'Current design'},...rows]})
const wheelOptions=computed(()=>arr(state.value?.wheels?.options))
const unique=v=>[...new Set(v.filter(Boolean))].sort()
const wheelSources=['Other SAndreasNG Vehicles','TransFender','Wheel Arch Angels','Loco Low Co.']
const wheelPacks=computed(()=>[...new Map(wheelOptions.value.filter(p=>p.source===wheelSources[0]).map(p=>[p.packId,{id:p.packId,label:p.packName}])).values()].sort((a,b)=>a.label.toLowerCase().localeCompare(b.label.toLowerCase())||a.id.localeCompare(b.id)))
const wheelCategories=computed(()=>unique(wheelOptions.value.filter(p=>p.source===wheelSources[0]&&p.packId===wheelPack.value).map(p=>p.category)))
function normalizeWheelFilters(){
  if(!wheelPacks.value.some(p=>p.id===wheelPack.value))wheelPack.value=wheelPacks.value.find(p=>p.id==='vanilla')?.id??wheelPacks.value[0]?.id??''
  if(wheelSource.value===wheelSources[0]&&wheelCategory.value!=='All'&&!wheelCategories.value.includes(wheelCategory.value))wheelCategory.value='All'
}
const filteredWheels=computed(()=>wheelOptions.value.filter(p=>p.source===wheelSource.value&&(wheelSource.value!==wheelSources[0]||(p.packId===wheelPack.value&&(wheelCategory.value==='All'||p.category===wheelCategory.value)))))
function wheelChoices(){return filteredWheels.value}
const upgradeGroups=computed(()=>arr(state.value?.upgrades?.groups))
const donorCategories=computed(()=>unique(donorOptions.value.filter(p=>p.packId===donorPack.value).flatMap(p=>p.tuner&&p.category!=='Tuners'?[p.category,'Tuners']:[p.category])).sort((a,b)=>a==='Tuners'?-1:b==='Tuners'?1:a.localeCompare(b)))
const filteredDonors=computed(()=>donorOptions.value.filter(p=>p.packId===donorPack.value&&(donorCategory.value==='Tuners'?p.tuner:p.category===donorCategory.value)))
function call(method,...args) { return callLua('envTraffic',method,args) }
function invalidate(context=false){
  if(!mounted)return
  dirty=true;sessionDirty=sessionDirty||context;revision++
  if(scheduled||reading.value||busy.value||lightweight.value)return
  scheduled=true
  Promise.resolve().then(()=>{scheduled=false;sync()})
}
function targetChanged(){
  if(lightweight.value)parameterBlocked.value=true
  invalidate(true)
}
function rosterChanged(reason){if(reason!=='pursuit_removed'&&reason!=='pursuit_deployed')targetChanged()}
function changed(actor){if(actor==null)targetChanged();else if(!state.value?.available||actor===state.value.actor)invalidate(section.value==='adjustment')}
function consumeLaunchTarget(){
  if(!mounted||lightweight.value||!launchTarget||!state.value)return
  const target=launchTarget;launchTarget=null
  if(state.value.split)selectPlayer(target.player,target.actor)
}
async function sync(duringBatch=false){
  if(!mounted||reading.value||busy.value||!dirty||(lightweight.value&&!duringBatch))return
  dirty=false;reading.value=true
  const request=revision, transition=sessionDirty
  sessionDirty=false
  try {
    const next=await call(transition?'updateCarConfigSession':'getCarConfigView',section.value,part.value,confirmed)
    if(!mounted)return
    if(next?.inputReset){sentPointer=null;sentKeyboard=null;sentHistory=null}
    if(request!==revision)return
    if(!next||typeof next.available!=='boolean')throw new Error('Invalid configuration response')
    if(next.sessionChanged){targetChanged();return}
    if(next.actor!==state.value?.actor){
      if(lightweight.value){parameterBlocked.value=true;pendingValues.value.clear()}
      hoveredHandling.value=null
      confirmation.value=null;configName.value='';plateDesigns.value=null;catalogRequest++
      rememberDonor();donorActor=undefined;donorRequest++;donorLoading.value=false
      wheelSource.value=wheelSources[0];wheelCategory.value='Sports & Super'
    }
    if(next.split&&!next.available){
      confirmed=false
      if(!arr(next.players).some(p=>p.id===targetPlayer.value))targetPlayer.value=arr(next.players)[0]?.id??null
    }
    if(next.actor!==state.value?.actor||next.part!==state.value?.part||!!next.gizmoMode!==!!state.value?.gizmoMode){sentPointer=null;sentKeyboard=null}
    if(confirmation.value&&(!next.available||next.section!=='saved'||!arr(next.configs).includes(confirmation.value.name)||(confirmation.value.action==='save'&&configName.value!==confirmation.value.name)))cancelConfirmation()
    state.value=next
    if(next.available)section.value=next.section
    if(next.wheels)normalizeWheelFilters()
    if(next.available&&next.section==='other'&&donorActor!==next.actor)loadDonorSource()
    syncGizmoPointer()
    syncGizmoKeyboard()
    if(next.plate)plateText.value=next.plate.text
    part.value=next.part||''
    if(next.available&&!settled){
      settled=true
      await nextTick()
      requestAnimationFrame(()=>requestAnimationFrame(()=>{
        if(mounted)window.bngApi.engineLua('if extensions.envTraffic then extensions.envTraffic.carConfigViewSettled() end')
      }))
    }
  }catch(e){if(mounted){sessionDirty=true;if(request===revision){notice.value=e.message;state.value={available:false};stopGizmoPointer();syncGizmoKeyboard()}}}
  finally{reading.value=false;consumeLaunchTarget();if(mounted&&dirty&&!lightweight.value)sync()}
}
async function selectPlayer(player,actor){
  if(!mounted||busy.value||uncertain.value||lightweight.value)return
  busy.value=true;notice.value=''
  try {
    const result=await call('selectCarConfigViewPlayer',player,actor)
    if(!mounted)return
    if(result?.ok===true){confirmed=true;section.value='saved';part.value=''}
    else notice.value=result?.reason||'Unable to select player vehicle'
  } catch(e){if(mounted)notice.value=e.message}
  finally{busy.value=false;if(mounted)invalidate(true)}
}
function confirmPlayer(){const p=arr(state.value?.players).find(p=>p.id===targetPlayer.value);if(p)selectPlayer(p.id,p.actor)}
function launched(event){cancelConfirmation();launchTarget=event.detail;targetChanged()}
function selectSection(id){if(busy.value||lightweight.value)return;hoveredHandling.value=null;confirmation.value=null;section.value=section.value===id?'':id;invalidate(true)}
function choosePart(id){if(lightweight.value)return;part.value=id;invalidate(true)}
function openPart(id){if(lightweight.value)return;section.value='adjustment';part.value=id;invalidate(true)}
function cycleChoice(kind,id,current,options,step){
  const rows=withNone(options,'Stock')
  const found=rows.findIndex(row=>row.id===current)
  const index=Math.max(0,found)
  const next=kind==='upgrade'&&current&&found<0
    ? (step>0&&rows.length>1?1:0)
    : (index+step+rows.length)%rows.length
  const value=rows[next].id
  return action(kind,{id,value})
}
const parameterQueue=[]
function scalarAction(key,value,name,payload){
  if(!mounted||sliderLocked.value||!state.value?.available)return Promise.resolve(false)
  pendingValues.value.set(key,value)
  const actor=state.value.actor, currentSection=section.value, currentPart=part.value
  return new Promise(resolve=>{
    parameterQueue.push({name,payload,actor,currentSection,currentPart,resolve})
    if(!lightweight.value)drainParameters()
  })
}
async function drainParameters(){
  lightweight.value=true
  let failure=''
  try {
    do {
      while(parameterQueue.length){
        const job=parameterQueue.shift()
        if(!mounted||uncertain.value||parameterBlocked.value||state.value?.actor!==job.actor||section.value!==job.currentSection||part.value!==job.currentPart){
          if(mounted&&!uncertain.value)failure='Vehicle context changed; pending adjustments discarded'
          job.resolve(false);continue
        }
        const ok=await action(job.name,job.payload,true)
        if(!ok)failure=notice.value
        job.resolve(ok)
      }
      // Writes remain ordered, with one authoritative projection after the queue drains.
      while(mounted&&dirty&&!reading.value&&!parameterQueue.length)await sync(true)
    }while(parameterQueue.length)
  } finally {
    pendingValues.value.clear()
    lightweight.value=false;parameterBlocked.value=false
    if(mounted){if(failure&&!notice.value)notice.value=failure;consumeLaunchTarget();if(dirty)sync()}
  }
}
async function action(name,payload={},light=false){
  cancelConfirmation()
  if(!mounted||(!light && locked.value)||!state.value?.available)return false
  const actor=state.value.actor
  busy.value=true;notice.value=''
  try {
    const result=await call('carConfigViewAction',actor,name,payload)
    if(!mounted)return false
    if(!result||typeof result.ok!=='boolean')throw new Error('Unknown customization outcome')
    notice.value=result.ok?'':(result.reason||'Customization failed')
    return result.ok
  }catch(e){if(mounted){uncertain.value=true;notice.value=e.message+'. Reopen this page before editing again.'}return false}
  finally{busy.value=false;invalidate(section.value==='adjustment')}
}
function adjust(id,value,extra={}){return action('adjust',{part:state.value.part,id,value,...extra})}
function resetAdjustment(id,extra={}){return action('resetAdjustmentField',{part:state.value.part,id,...extra})}
async function choices(kind,key=''){
  const actor=state.value?.actor, request=++catalogRequest
  try {
    const rows=await call('getCarConfigChoices',actor,kind,key)
    if(mounted&&request===catalogRequest&&actor===state.value?.actor)return arr(rows)
  }catch(e){if(mounted&&request===catalogRequest)notice.value=e.message}
  return null
}
async function loadPlates(){const rows=await choices('plates');if(rows)plateDesigns.value=rows}
function rememberDonor(){
  if(donorKey.value)donorSelections[donorSource.value]={key:donorKey.value,part:donorPart.value}
}
function changeDonorSource(source){rememberDonor();donorSource.value=source;loadDonorSource()}
async function donorQuery(kind,key=''){
  const actor=state.value?.actor,request=++donorRequest
  donorLoading.value=true
  try {
    const data=await call('getCarConfigChoices',actor,kind,key)
    if(mounted&&request===donorRequest&&actor===state.value?.actor)return data
  }catch(e){if(mounted&&request===donorRequest)notice.value=e.message}
  finally{if(request===donorRequest)donorLoading.value=false}
}
async function loadDonorSource(){
  donorActor=state.value.actor;donorOptions.value=[];donorParts.value=[];donorKey.value='';donorPart.value=''
  const source=donorSource.value, saved=donorSelections[source]
  const data=await donorQuery(source)
  if(!data)return
  if(source==='donors'){
    donorOptions.value=arr(data.vehicles)
    donorPacks.value=arr(data.packs).map(p=>({id:p.id,label:p.name}))
    if(!donorPacks.value.some(p=>p.id===donorPack.value))donorPack.value=donorPacks.value[0]?.id??''
    if(!donorCategories.value.includes(donorCategory.value))donorCategory.value=donorCategories.value[0]??''
    donorKey.value=filteredDonors.value.find(p=>p.id===saved?.key)?.id??filteredDonors.value[0]?.id??''
  }else{
    donorOptions.value=arr(data)
    donorKey.value=donorOptions.value.find(p=>p.id===saved?.key)?.id??donorOptions.value[0]?.id??''
  }
  loadDonorParts(donorKey.value===saved?.key?saved.part:undefined)
}
function refreshDonorVehicles(){
  if(!donorCategories.value.includes(donorCategory.value))donorCategory.value=donorCategories.value[0]??''
  donorKey.value=filteredDonors.value[0]?.id??''
  loadDonorParts()
}
async function loadDonorParts(preferred){
  donorParts.value=[];donorPart.value=''
  if(!donorKey.value){donorRequest++;return}
  const data=await donorQuery(donorSource.value==='donors'?'donorParts':'upgradeParts',donorKey.value)
  if(data){donorParts.value=arr(data);donorPart.value=donorParts.value.find(p=>p.id===preferred)?.id??donorParts.value[0]?.id??''}
}
function commitPlate(value){if(value!==state.value?.plate?.text)action('plate',{id:'text',value})}
function saveConfig(){const name=configName.value;if(overwriteConfig.value){confirmation.value={action:'save',name};return}action('save',{value:name})}
async function loadConfig(name){if(await action('load',{value:name}))configName.value=name}
function cancelConfirmation(){if(confirmation.value)confirmation.value=null}
function cancelConfirmationOutside(event){if(confirmation.value&&!event.target?.closest?.('[data-config-confirm]'))cancelConfirmation()}
function deleteConfig(name){confirmation.value={action:'deleteConfig',name}}
function confirmConfig(){const request=confirmation.value;confirmation.value=null;if(!request||locked.value)return;if(request.action==='save'&&(configName.value!==request.name||!overwriteConfig.value))return;action(request.action,{value:request.name})}
onMounted(()=>{mounted=true;getUINavServiceInstance().setFilteredEvents([UI_EVENTS.rotate_h_cam,UI_EVENTS.rotate_v_cam]);document.addEventListener('focusin',gizmoFocusChanged);document.addEventListener('focusout',gizmoFocusChanged);document.addEventListener('sang-car-config-launch',launched);pageReady.value=true;window.bridge.events.on('EnvTrafficManageRosterChanged',rosterChanged);window.bridge.events.on('EnvTrafficCarConfigChanged',changed);window.bridge.events.on('EnvTrafficCarConfigGizmoMode',gizmoModeChanged);window.bridge.events.on('EnvTrafficCarConfigHistoryShortcut',historyShortcut);invalidate()})
onUnmounted(()=>{mounted=false;getUINavServiceInstance().clearFilteredEvents();document.removeEventListener('focusin',gizmoFocusChanged);document.removeEventListener('focusout',gizmoFocusChanged);donorRequest++;document.removeEventListener('sang-car-config-launch',launched);stopGizmoPointer();revision++;catalogRequest++;window.bridge.events.off('EnvTrafficManageRosterChanged',rosterChanged);window.bridge.events.off('EnvTrafficCarConfigChanged',changed);window.bridge.events.off('EnvTrafficCarConfigGizmoMode',gizmoModeChanged);window.bridge.events.off('EnvTrafficCarConfigHistoryShortcut',historyShortcut);window.bngApi.engineLua('if extensions.envTraffic then extensions.envTraffic.closeCarConfigView() end')})
</script>
<style scoped>
.sang-config { box-sizing:border-box; width:100%; height:100%; min-height:65vh; background:var(--bng-off-black,rgba(15,15,15,.95)); font-family:Overpass,sans-serif; color:white; border-radius:.35em; display:flex; flex-direction:column; overflow:hidden; }
.sang-config * { box-sizing:border-box; }
.sang-config header { flex:0 0 auto; padding:.75em 1em; font-size:1.2em; font-weight:700; border-bottom:2px solid #dc731f; display:flex; align-items:center; justify-content:space-between; gap:.5em; }
.player-badge { background:rgba(255,255,255,.16); border-radius:4px; color:#fff; font-size:.85rem; font-weight:500; padding:.4em .65em; white-space:nowrap; }
.toolbar { flex:0 0 auto; padding:.65em .8em; display:flex; flex-direction:column; gap:.4em; }
.sang-scroll { flex:1 1 0; min-height:0; overflow-y:auto; padding:.35em .6em .7em; }
.sang-section { margin-bottom:.4em; }
.section-heading { width:100%; text-align:left; background:#252525; color:inherit; font:inherit; font-weight:600; border:0; border-radius:3px; padding:.7em; cursor:pointer; }
.sang-body { padding:.7em; display:flex; flex-direction:column; gap:.75em; }
.sang-note, small { color:#bcbcbc; font-size:.85em; }
.notice { background:#422c1b; border-left:2px solid #e87928; padding:.5em; overflow-wrap:anywhere; }
h3 { margin:.35em 0 0; font-size:1em; border-top:1px solid #555; padding-top:.65em; }
.group { display:flex; flex-direction:column; gap:.65em; }
.row { display:flex; align-items:center; gap:.5em; }
.config-save-row { display:flex; width:100%; gap:.5em; }
.config-save-row > * { flex:1 1 0; min-width:0; max-width:none; margin:0; }
.wrap { flex-wrap:wrap; }
.config-select-field, label:not(.row):not(.check) { display:flex; flex-direction:column; gap:.35em; }
.check { display:flex; align-items:center; gap:.5em; }
input[type=checkbox] { accent-color:var(--bng-orange-550,#f60); }
.part-card { display:flex; flex-direction:column; gap:.5em; padding:.55em; background:#252525; border-radius:3px; }
.part-card button { background:#34383e; color:inherit; border:1px solid #666; border-radius:3px; padding:.35em .55em; cursor:pointer; font:inherit; }
:disabled { opacity:.5; cursor:default; }

.sang-config :deep(button:not(:disabled):hover), .sang-config :deep(summary:hover) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }
.sang-config :deep(button:not(:disabled):focus-visible), .sang-config :deep(input:not(:disabled):focus-visible), .sang-config :deep(summary:focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sang-config :deep(input:not(:disabled):hover) { outline:1px solid var(--bng-orange-550,#f60); outline-offset:1px; }

.sang-config :deep(button:not(:disabled).focus-visible), .sang-config :deep(input:not(:disabled).focus-visible), .sang-config :deep([bng-nav-item].focus-visible) { outline:2px solid var(--bng-orange-550,#f60); outline-offset:-2px; }
.sang-config :deep(label:has(input:not(:disabled)):hover), .sang-config :deep(label:has(input.focus-visible)) { box-shadow: inset 0 0 0 1px var(--bng-orange-550,#f60); }

/* Crossfire does not exclude disabled elements by default. Keep their layout,
   but remove them from native spatial navigation and hit testing. */
.sang-config :deep([disabled]), .sang-config :deep([disabled] *) { pointer-events: none !important; }

.options-info-panel {
  flex: 0 0 auto;
  min-height: 5.2em;
  padding: 0.7em 1em;
  border-top: 1px solid rgba(255, 255, 255, 0.1);
  background: rgba(0, 0, 0, 0.28);

  .info-header {
    display: flex;
    justify-content: space-between;
    align-items: baseline;
    gap: 1em;
    margin-bottom: 0.25em;
  }

  .info-title {
    font-weight: 600;
    color: #fff;
  }

  .info-default,
  .info-empty {
    color: #aaa;
    font-size: 0.9em;
  }

  .info-desc {
    color: #ccc;
    line-height: 1.35;
    white-space: pre-line;
  }
}
</style>
