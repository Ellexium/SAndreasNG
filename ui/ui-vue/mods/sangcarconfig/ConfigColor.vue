<template>
  <div class="color-editor">
    <div class="swatch" :style="{backgroundColor:`rgb(${previewColor.join(',')})`}" :aria-label="'Current RGB '+previewColor.join(', ')"></div>
    <label class="check"><input type="checkbox" v-model="usePicker" :disabled="disabled" /> Use color picker</label>
    <div v-if="usePicker" @mousedown.capture="beginPicker" @mouseup="finishPicker" @mouseleave="finishPicker" @change="finishPicker">
      <BngColorPicker :model-value="pickerColor" view="luminosity" :disabled="disabled" @change="pickerChanged" />
    </div>
    <template v-else>
    <ConfigNumber v-for="(channel,i) in channels" :key="channel" live-preview :label="channel" :value="value[i]" :original="original[i]" :min="0" :max="255" :step="1" :disabled="disabled" @preview="v=>previewChannel(i,v)" @change="v=>setChannel(i,v)" @reset="setChannel(i,original[i])" />
    <ConfigNumber label="Brightness" live-preview :value="Math.round(hsv[2]*100)" :original="Math.round(defaultHsv[2]*100)" :min="0" :max="100" :step="1" :disabled="disabled" @preview="v=>previewHsv(2,v)" @change="v=>setHsv(2,v/100)" @reset="setHsv(2,defaultHsv[2])" />
    <ConfigNumber label="Saturation" live-preview :value="Math.round(hsv[1]*100)" :original="Math.round(defaultHsv[1]*100)" :min="0" :max="100" :step="1" :disabled="disabled" @preview="v=>previewHsv(1,v)" @change="v=>setHsv(1,v/100)" @reset="setHsv(1,defaultHsv[1])" />
    </template>
    <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" :disabled="disabled || value.every((v,i)=>v===original[i])" @click="$emit('change',[...original])">Restore original color</button>
  </div>
</template>
<script setup>
import { vBngOnUiNav } from '@/common/directives'
import { computed, ref, watch, nextTick } from 'vue'
import { BngColorPicker } from '@/common/components/base'
import ConfigNumber from './ConfigNumber.vue'
const props=defineProps({value:Array,original:Array,disabled:Boolean})
const emit=defineEmits(['change'])
const channels=['Red','Green','Blue']
function toHsv(rgb){
  const [r,g,b]=rgb.map(v=>v/255),max=Math.max(r,g,b),min=Math.min(r,g,b),d=max-min
  let h=0
  if(d)h=max===r?((g-b)/d+6)%6:max===g?(b-r)/d+2:(r-g)/d+4
  return [h,max?d/max:0,max]
}
function toRgb([h,s,v]){
  const f=n=>{const k=(n+h)%6;return Math.round(255*(v-v*s*Math.max(0,Math.min(k,4-k,1))))}
  return [f(5),f(3),f(1)]
}
const hsv=computed(()=>toHsv(props.value)),defaultHsv=computed(()=>toHsv(props.original))
const usePicker=ref(true)
function rgbToHsl(rgb){
  const [h,s,v]=toHsv(rgb), l=v*(1-s/2)
  return {hue:h/6,saturation:l===0||l===1?0:(v-l)/Math.min(l,1-l),luminosity:l}
}
function hslToRgb({hue,saturation,luminosity}){
  const l=luminosity, v=l+saturation*Math.min(l,1-l)
  return toRgb([(hue%1)*6,v===0?0:2*(1-l/v),v])
}
const pickerColor=ref(rgbToHsl(props.value))
let picking=false, pending=null, generation=0
function beginPicker(){if(!props.disabled){picking=true;pending=null;generation++}}
function commitPicker(rgb){
  if(!props.disabled && rgb.some((v,i)=>v!==props.value[i]))emit('change',rgb)
}
function pickerChanged(color){
  if(props.disabled||!usePicker.value)return
  const rgb=hslToRgb(color)
  preview.value=rgb
  if(picking)pending=rgb
  else commitPicker(rgb)
}
function finishPicker(){
  if(!picking)return
  const token=generation
  // Native picker emits its final mouse position on nextTick.
  nextTick(()=>{
    if(!picking||token!==generation)return
    picking=false
    const rgb=pending;pending=null
    if(rgb)commitPicker(rgb)
  })
}
watch(usePicker,()=>{generation++;picking=false;pending=null;preview.value=null;pickerColor.value=rgbToHsl(props.value)})
const preview=ref(null)
const previewColor=computed(()=>preview.value??props.value)
watch(()=>props.value,(next,previous)=>{if(!previous||next.some((v,i)=>v!==previous[i])){if(!picking){preview.value=null;pickerColor.value=rgbToHsl(next)}}})
function previewChannel(i,v){if(v===null){preview.value=null;return}const next=[...props.value];next[i]=Math.round(v);preview.value=next}
function previewHsv(i,v){if(v===null){preview.value=null;return}const next=[...hsv.value];next[i]=v/100;preview.value=toRgb(next)}
function setChannel(i,v){const next=[...props.value];next[i]=Math.round(v);emit('change',next)}
function setHsv(i,v){const next=[...hsv.value];next[i]=v;emit('change',toRgb(next))}
</script>
<style scoped>
.color-editor { display:flex; flex-direction:column; gap:.65em; }
.check { display:flex; align-items:center; gap:.5em; }
input[type=checkbox] { accent-color:var(--bng-orange-550,#f60); }
.swatch { height:2.5em; border:1px solid #777; border-radius:4px; }
button { background:#34383e; color:inherit; border:1px solid #666; border-radius:3px; padding:.45em; font:inherit; cursor:pointer; }
:disabled { opacity:.5; cursor:default; }
</style>
