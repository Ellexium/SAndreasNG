// Native tutorial target IDs identify the exact controls, independently of language.
// No Vue instance inspection, render interception, or replacement of native functions.
const event = "EnvTrafficOpenCarConfig"
const tag = "[EnvTraffic.CarConfig]"
const tabSelector = '.pause-layout .menu-tabs .tab-item[data-bng-tutorial-highlight="pause.tab.mod:sangvehicles"]'
const buttonSelector = '.pause-layout .pause-rail-button[data-bng-tutorial-highlight="pause.rail.sangCarConfig"]'
let cancel
let listening = false

function open(payload) {
  cancel?.()
  if (!Number.isInteger(payload?.actor)) return
  let tabClicked = false
  let buttonClicked = false
  let observer, timeout
  const stop = () => {
    observer?.disconnect()
    clearTimeout(timeout)
    cancel = undefined
  }
  cancel = stop
  const uniqueVisible = selector => {
    const items = [...document.querySelectorAll(selector)].filter(el => el.getClientRects().length && !el.disabled && el.getAttribute("aria-disabled") !== "true")
    return items.length === 1 ? items[0] : null
  }
  const advance = () => {
    if (buttonClicked) {
      if (document.querySelector('.pause-layout [data-sang-car-config-ready]')) {
        stop()
        document.dispatchEvent(new CustomEvent('sang-car-config-launch', { detail: payload }))
        console.info(`${tag} OPENED actor=${payload.actor}`)
      }
      return
    }
    const tab = uniqueVisible(tabSelector)
    if (!tab) return
    const button = uniqueVisible(buttonSelector)
    if (button && tab.classList.contains("tab-active-tab")) {
      buttonClicked = true
      button.click()
    } else if (!tabClicked && !tab.classList.contains("tab-active-tab")) {
      tabClicked = true
      tab.click()
    }
  }
  observer = new MutationObserver(advance)
  observer.observe(document.body, { subtree: true, childList: true, attributes: true, attributeFilter: ["class", "data-bng-tutorial-highlight", "data-sang-car-config-ready"] })
  timeout = setTimeout(() => {
    stop()
    console.warn(`${tag} OPEN_FAILED SAndreasNG target unavailable; open Vehicle Config manually`)
  }, 5000)
  advance()
}
export function onLoad() {
  if (listening) return
  if (typeof window.bridge?.events?.on !== "function" || typeof window.bridge?.events?.off !== "function") {
    console.warn(`${tag} OPEN_FAILED native event API unavailable`)
    return
  }
  window.bridge.events.on(event, open)
  listening = true
}
export function onUnload() {
  cancel?.()
  if (!listening) return
  window.bridge.events.off(event, open)
  listening = false
}
