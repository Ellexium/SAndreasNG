<template>
  <div class="config-dropdown" :class="{'is-open':open}" @keydown.esc.stop="closeAndFocus" v-bng-on-ui-nav:back="open ? closeAndFocus : null">
    <div v-if="open" class="dropdown-backdrop" @click.stop.prevent="open=false"></div>
    <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" ref="trigger" class="dropdown-selected" :aria-label="label" :aria-expanded="open" :disabled="disabled" @click.stop.prevent="open=!open">
      <span>{{ selectedLabel }}</span><span class="dropdown-arrow">▼</span>
    </button>
    <div v-if="open" class="dropdown-list" v-bng-ui-nav-scroll>
      <button v-bng-on-ui-nav:ok.asMouse.focusRequired v-for="opt in options" :key="opt.id" type="button" class="dropdown-option" :class="{'is-active':modelValue===opt.id}" :disabled="disabled" @click.stop.prevent="choose(opt.id)">{{ opt.label }}</button>
    </div>
  </div>
</template>
<script setup>
import { vBngUiNavScroll, vBngOnUiNav } from '@/common/directives'
import { computed, ref, watch } from 'vue'
const props=defineProps({modelValue:[String,Number],options:Array,label:String,disabled:Boolean,displayLabel:String})
const emit=defineEmits(['update:modelValue'])
const open=ref(false)
const trigger=ref(null)
function closeAndFocus(){open.value=false;trigger.value?.focus();return true}
const selectedLabel=computed(()=>props.options.find(o=>o.id===props.modelValue)?.label ?? props.displayLabel ?? 'Select option')
watch(()=>props.disabled,v=>{if(v)open.value=false})
function choose(id){closeAndFocus();if(!props.disabled&&id!==props.modelValue)emit('update:modelValue',id)}
</script>
<style scoped>
/* SpinBlur RadialBlurSettings: custom selected row, backdrop and option list.
   Keep the list in flow so the SANG scroll container cannot clip its options. */
.dropdown-backdrop { position:fixed; inset:0; z-index:9998; }
.config-dropdown { position:relative; flex:1 1 auto; min-width:0; }
.config-dropdown.is-open { z-index:9999; }
.dropdown-selected,.dropdown-option { width:100%; font:inherit; color:white; text-align:left; cursor:pointer; background:rgba(0,0,0,.4); border:1px solid rgba(255,255,255,.2); border-radius:4px; padding:.45em .75em; }
.dropdown-selected { position:relative; display:flex; align-items:center; justify-content:space-between; gap:.5em; user-select:none; }
.dropdown-selected span:first-child { overflow-wrap:anywhere; }
.dropdown-arrow { font-size:.7em; opacity:.6; }
.is-open .dropdown-selected { z-index:9999; border-color:var(--bng-orange-550,#f60); }
.dropdown-list { position:relative; z-index:9999; margin-top:4px; max-height:14em; overflow-y:auto; background:#141414; border:1px solid #555; border-radius:4px; box-shadow:0 6px 18px rgba(0,0,0,.45); }
.dropdown-option { display:block; border:0; border-radius:0; background:transparent; }
.dropdown-option:hover,.dropdown-option:focus { background:rgba(255,255,255,.08); }
.dropdown-option.is-active { color:var(--bng-orange-550,#f60); background:rgba(255,102,0,.08); }
:disabled { opacity:.45; cursor:default; }
</style>
