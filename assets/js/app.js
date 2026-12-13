import "phoenix_html"
// After phoenix_html: replaces its window.confirm for data-confirm with an in-app dialog.
import "./confirm_dialog"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/quantum_billing"
import topbar from "../vendor/topbar"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {
    ...colocatedHooks,
    RefreshButton: {
      mounted() {
        const updateBusy = () => {
          const busy =
            this.el.classList.contains("phx-click-loading") ||
            this.el.classList.contains("phx-submit-loading")

          this.el.setAttribute("aria-busy", String(busy))
        }

        this.refreshButtonObserver = new MutationObserver(updateBusy)
        this.refreshButtonObserver.observe(this.el, {
          attributes: true,
          attributeFilter: ["class"],
        })

        updateBusy()
      },
      destroyed() {
        this.refreshButtonObserver?.disconnect()
      },
    },
  },
})

// Progress bar on live navigation and form submits.
topbar.config({barColors: {0: "#18181b"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

liveSocket.connect()

window.liveSocket = liveSocket

// Dev only: server logs in the console, and c/d + click opens the editor.
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    reloader.enableServerLogs()

    // "c" + click: caller; "d" + click: component definition.
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

