<template>
  <div class="config-field">
    <label>{{ label }}</label>
    <div class="config-number">
      <CommitSlider :live-preview="livePreview" v-if="!numberOnly" :aria-label="label" :min="low" :max="high" :step="step" :value="display" :disabled="disabled" @commit="commit" @preview="v=>$emit('preview',v)" />
      <BngInput class="number-input" type="number" :label="label + ' value'" :min="low" :max="high" :step="step" :model-value="display" :disabled="disabled" :show-external-button="false" :clamp-on-blur="false" no-spinners
        @update:model-value="v=>draft=v" @blur="commitNumber" @enter="commitNumber" />
      <button v-bng-on-ui-nav:ok.asMouse.focusRequired type="button" class="reset" :aria-label="'Restore ' + label" :title="'Restore original: ' + original" :disabled="disabled || value === original" @click="draft = null; $emit('reset')">↶</button>
    </div>
  </div>
</template>
<script setup>
import { vBngOnUiNav } from '@/common/directives'
import { computed, ref, watch } from 'vue'
import CommitSlider from './CommitSlider.vue'
import { BngInput } from '@/common/components/base'

const props = defineProps({ label: String, value: Number, original: Number, min: Number, max: Number, step: Number, disabled: Boolean, numberOnly: Boolean, livePreview: Boolean })
const emit = defineEmits(['change', 'reset', 'preview'])
const draft = ref(null)
const display = computed(() => draft.value ?? props.value)
const low = computed(() => Math.min(props.min, props.value, props.original))
const high = computed(() => Math.max(props.max, props.value, props.original))
watch(() => props.value, () => { draft.value = null })
function commitNumber(value) {
  if (draft.value !== null) commit(value)
}
function commit(value) {
  const n = Number(value)
  draft.value = null
  if (props.disabled || value === '' || value === null || !Number.isFinite(n)) return
  const normalized = Math.max(props.min, Math.min(props.max, n))
  if (n === props.original && n !== props.value) emit('reset')
  else if (normalized !== props.value) emit('change', normalized)
}
</script>
<style scoped>
.config-field { display:flex; flex-direction:column; gap:.3em; }
.config-number { display:flex; align-items:center; gap:.5em; }
.number-input { width:8em; min-width:0; }
.number-input:first-child { flex:1; }
.number-input :deep(.external-label) { display:none; }
.reset { background:#30343b; color:inherit; border:1px solid #666; border-radius:3px; font:inherit; font-size:1.25em; padding:0 .4em; cursor:pointer; }
:disabled { opacity:.45; cursor:default; }
</style>
