<template>
  <BngSlider ref="slider" class="sa-commit-slider" :model-value="value" :min="min" :max="max" :step="step"
    :disabled="disabled" :emit-while-dragging="livePreview" :debounce="livePreview ? 0 : 500" :ui-nav-focus="{direction:'horizontal'}"
    v-bng-on-ui-nav:focus_ud,focus_u,focus_d.focusRequired="exitVertical"
    @interaction-start="interacting=true" @interaction-end="finish" @update:model-value="update" />
</template>
<script setup>
import { ref } from 'vue'
import { BngSlider } from '@/common/components/base'
import { vBngOnUiNav } from '@/common/directives'
import { useScopedNav } from '@/services/scopedNav/api'
import { handleUINavEvent } from '@/services/crossfire'
const props=defineProps({value:Number,min:[Number,String],max:[Number,String],step:[Number,String],disabled:Boolean,livePreview:Boolean})
const emit=defineEmits(['commit','preview'])
const slider=ref(null), nav=useScopedNav()
let interacting=false, pending=null
function update(value){
  if(props.disabled)return
  if(props.livePreview){emit('preview',value);if(interacting){pending=value;return}}
  emit('commit',value)
}
function finish(){
  interacting=false
  if(pending!==null){const value=pending;pending=null;if(!props.disabled)emit('commit',value)}
}
function exitVertical(event){
  const root=slider.value?.$el
  if(!root?.contains(document.activeElement))return true
  const scope=nav.getScopeForElement(root)
  if(!scope||!nav.isActiveScope(scope.scopeId))return true
  if(Math.abs(Number(event.detail.value)||0)<.5)return true
  nav.deactivateScope(scope.scopeId)
  handleUINavEvent(event,root.closest('.sang-config,.sa-menu'))
  return false
}
</script>
<style scoped>
.sa-commit-slider {flex:1;min-width:0;width:100%;margin:0;}
</style>
