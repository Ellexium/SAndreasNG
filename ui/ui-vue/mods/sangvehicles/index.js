import { lua } from '@/bridge'
const id = 'sangvehicles'
const buttons = [
  {id: 'sangvehicles-manage', label: 'Vehicles', icon: 'car', componentName: '/ui/ui-vue/mods/sangvehicles/SANGVehicles.vue'},
  {id: 'sangCarConfig', label: 'Vehicle Config', icon: 'carTop', componentName: '/ui/ui-vue/mods/sangcarconfig/SANGCarConfig.vue'},
  {id: 'sandreasng.settings', label: 'Traffic and Pursuit', icon: 'carTop', componentName: '/ui/ui-vue/mods/sandreasng/SAndreasNGSettings.vue'},
  {id: 'sandreasng.cameraSettings', label: 'Camera Settings', icon: 'carTop', componentName: '/ui/ui-vue/mods/sandreasng/OrbitSettings.vue'},
]
let loaded = false, shown = null, queue = Promise.resolve(), eventRevision = 0
const api = lua.extensions.ui_pause_actions
async function register(entry) {
  const result = await api.registerModButton({...entry, tabId: id})
  if (!result?.success) throw new Error(`SAndreasNG button registration failed: ${entry.id}`)
}
async function unregister(entry) {
  const result = await api.unregisterModButton(entry.id)
  if (!result?.success && result?.reason !== 'not_found') throw new Error(`SAndreasNG button removal failed: ${entry.id}`)
}
function refresh(split) {
  queue = queue.catch(console.error).then(async () => {
    if (!loaded || shown === !split) return
    if (split) {
      await unregister(buttons[0])
    } else {
      // The native registry appends registrations. Rebuild in canonical order.
      for (const entry of buttons) await unregister(entry)
      for (const entry of buttons) await register(entry)
    }
    shown = !split
  })
  return queue
}
function splitChanged(enabled) { eventRevision++; refresh(enabled === true).catch(console.error) }
export async function onLoad() {
  const tab = await api.registerModTab({id, label: 'SAndreasNG', icon: 'car'})
  if (!tab?.success) throw new Error('SAndreasNG tab registration failed')
  // Queue lifecycle events behind unconditional initial registration.
  loaded = true
  window.bridge.events.on('EnvTrafficSplitScreenChanged', splitChanged)
  queue = (async () => {
    for (const entry of buttons) await register(entry)
    shown = true
  })()
  try { await queue } catch (err) { await onUnload(); throw err }
  // EnvTraffic may not yet be exported by the bridge. Its load hook also
  // publishes the current state, so a missing extension is not fatal.
  const revision = eventRevision
  try {
    const traffic = lua.extensions.envTraffic
    if (typeof traffic?.selectorSplitActive === 'function') {
      const split = await traffic.selectorSplitActive()
      if (loaded && revision === eventRevision) await refresh(split === true)
    }
  } catch (err) { console.warn('SAndreasNG split-screen synchronization deferred', err) }
}
export async function onUnload() {
  loaded = false
  window.bridge.events.off('EnvTrafficSplitScreenChanged', splitChanged)
  await queue.catch(console.error)
  await api.unregisterModTab(id)
  shown = null
}
