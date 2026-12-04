import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

// Live model inventory and state from the local `lodger` service
// (http://127.0.0.1:8181). Polls once at startup and every 2 seconds while the
// agents panel is open; degrades silently when `lodger` is not running.
Item {
  id: root
  visible: false

  property bool active: false
  property bool available: false
  property var models: []
  property var status: ({})
  property string _lastKey: ""

  function refresh() {
    if (!pollProcess.running) pollProcess.running = true
  }

  function unload() {
    if (!unloadProcess.running) unloadProcess.running = true
  }

  function clear() {
    if (_lastKey === "" && !available && models.length === 0) return
    _lastKey = ""
    available = false
    models = []
    status = ({})
  }

  function formatName(id) {
    var parts = String(id || "").split("-").filter(function(p) { return p !== "" })
    if (parts.length === 0) return String(id || "")
    var words = parts.map(function(part) {
      if (/^a?\d+(\.\d+)?b$/i.test(part)) return part.toUpperCase()
      return part.charAt(0).toUpperCase() + part.slice(1)
    })
    var out = []
    for (var i = 0; i < words.length; i++) {
      var cur = words[i]
      if (i > 0 && /^\d+(\.\d+)?B$/.test(words[i - 1]) && /^A\d+(\.\d+)?B$/.test(cur))
        out[out.length - 1] = out[out.length - 1] + "-" + cur
      else
        out.push(cur)
    }
    return out.join(" ")
  }

  function vendorFor(id) {
    var lower = String(id || "").toLowerCase()
    if (lower.indexOf("qwen") === 0) return "qwen"
    if (lower.indexOf("inkling") === 0) return "thinkingmachines"
    if (lower.indexOf("deepseek") === 0) return "deepseek"
    if (lower.indexOf("glm") === 0) return "zai"
    if (lower.indexOf("minimax") === 0) return "minimax"
    if (lower.indexOf("kimi") === 0) return "kimi"
    if (lower.indexOf("mistral") === 0 || lower.indexOf("ministral") === 0) return "vibe"
    return "local"
  }

  function applyPayload(raw) {
    try {
      var parsed = JSON.parse(String(raw || ""))
      var list = parsed && parsed.models && Array.isArray(parsed.models.data) ? parsed.models.data : null
      var st = parsed && parsed.status && typeof parsed.status === "object" && !Array.isArray(parsed.status) ? parsed.status : null
      if (!list || !st) {
        clear()
        return
      }
      var statusMap = st.models && typeof st.models === "object" ? st.models : {}
      var defId = String(st["default"] || "")
      var out = []
      for (var i = 0; i < list.length; i++) {
        var item = list[i]
        var id = item && item.id ? String(item.id) : ""
        if (!id) continue
        var msg = String(statusMap[id] || "")
        if (msg.indexOf("not served:") === 0) continue
        var ctx = item.context_window != null ? Number(item.context_window)
          : (item.meta && item.meta.n_ctx != null ? Number(item.meta.n_ctx) : null)
        out.push({
          id: id,
          name: formatName(id),
          vendor: vendorFor(id),
          context: isFinite(ctx) && ctx > 0 ? ctx : null,
          vision: item.vision === true,
          reasoning: item.reasoning === true,
          isDefault: id === defId
        })
      }
      var eng = st.engine || null
      var stableKey = JSON.stringify({
        models: out,
        model: String(st.model || ""),
        ready: st.ready === true,
        where: String(st.where || ""),
        switching_to: String(st.switching_to || ""),
        engModel: eng ? String(eng.model || "") : "",
        engStopping: eng ? Boolean(eng.stopping) : false,
        engVram: eng && eng.now ? Number(eng.now.vram || 0) : 0,
        engPeakVram: eng && eng.peak ? Number(eng.peak.model_vram || 0) : 0,
        planGpuEst: st.plan ? Number(st.plan.gpu_est || 0) : 0
      })
      if (stableKey === _lastKey && available) return
      _lastKey = stableKey
      available = true
      models = out
      status = st
    } catch (e) {
      clear()
    }
  }

  function stateFor(id) {
    var st = root.status || {}
    var eng = st.engine || null
    var where = String(st.where || "asleep")
    var isEng = !!eng && String(eng.model || "") === id
    var isCur = String(st.model || "") === id || String(st.switching_to || "") === id || isEng
    var unit = "inactive"
    var subState = "dead"
    if (String(st.switching_to || "") === id || (isCur && where !== "asleep" && st.ready !== true && isEng && !eng.stopping)) {
      unit = "activating"
      subState = "starting"
    } else if (isEng && eng.stopping) {
      unit = "deactivating"
      subState = "stopping"
    } else if (isCur && st.ready === true && where !== "asleep") {
      unit = "active"
      subState = "running"
    }
    var vramBytes = 0
    if (unit === "active" || unit === "activating") {
      vramBytes = Number(
        (eng && eng.now && eng.now.vram)
        || (eng && eng.peak && eng.peak.model_vram)
        || (st.plan && st.plan.gpu_est)
        || 0
      )
    }
    var vramGib = vramBytes > 0 ? Math.round(vramBytes / (1024 * 1024 * 1024)) : null
    return {
      lodger: true,
      recipe: id,
      kind: "text",
      unit: unit,
      sub_state: subState,
      fits: true,
      shared: false,
      where: where,
      vram_gib: vramGib,
      error: "",
      since_ms: Date.now()
    }
  }

  function subtitleFor(id, context, st) {
    var parts = []
    var ctx = Number(context || 0)
    var ctxPart = ctx > 0 ? Commons.I18n.formatNumber(Math.round(ctx / 1024), 0) + "K context" : ""
    if (st && st.unit === "active") {
      if (st.vram_gib) parts.push(Commons.I18n.formatNumber(st.vram_gib, 0) + " GB VRAM")
      if (ctxPart) parts.push(ctxPart)
      parts.push(st.where === "cpu" ? "On CPU" : "On GPU")
    } else if (st && st.unit === "activating") {
      parts.push("Loading…")
      if (ctxPart) parts.push(ctxPart)
    } else if (st && st.unit === "deactivating") {
      parts.push("Unloading…")
      if (ctxPart) parts.push(ctxPart)
    } else {
      if (ctxPart) parts.push(ctxPart)
      parts.push("Ready · lodger")
    }
    return parts.join(" · ")
  }

  onActiveChanged: if (active) refresh()
  Component.onCompleted: refresh()

  Timer {
    interval: 2000
    running: root.active
    repeat: true
    onTriggered: root.refresh()
  }

  Process {
    id: pollProcess
    command: ["bash", "-c",
      "m=$(curl -sf --max-time 2 http://127.0.0.1:8181/v1/models) && s=$(curl -sf --max-time 2 http://127.0.0.1:8181/lodger/status) && printf '{\"models\":%s,\"status\":%s}\\n' \"$m\" \"$s\""]
    stdout: StdioCollector { id: pollOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.clear()
        return
      }
      root.applyPayload(pollOut.text)
    }
  }

  Process {
    id: unloadProcess
    command: ["curl", "-sf", "--max-time", "5", "-X", "POST", "http://127.0.0.1:8181/lodger/unload"]
    onExited: root.refresh()
  }
}
