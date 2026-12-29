"use strict";

const $ = (selector) => document.querySelector(selector);

let currentStatus = null;
let statusError = null;
let actionError = null;
let busy = false;
let refreshing = false;
let dismissedErrorAt = null;
let lastLogOptionsKey = "";
let logProfile = null;
let logLoading = false;
let lastLogText = "";
let logRefreshTimer = null;

function esc(value) {
  return String(value == null ? "" : value).replace(/[&<>"']/g, (char) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  }[char]));
}

function fmtBytes(bytes) {
  if (bytes == null) return "–";
  const units = ["B", "KiB", "MiB", "GiB", "TiB"];
  let value = Number(bytes);
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return (unit === 0 ? value.toFixed(0) : value.toFixed(1)) + " " + units[unit];
}

function fmtMiB(mib) {
  if (mib == null) return "–";
  return Number(mib) >= 1024 ? (Number(mib) / 1024).toFixed(1) + " GiB" : Math.round(Number(mib)) + " MiB";
}

function fmtUptime(seconds) {
  if (seconds == null) return "–";
  const total = Math.max(0, Math.floor(Number(seconds)));
  const days = Math.floor(total / 86400);
  const hours = Math.floor((total % 86400) / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const secs = total % 60;
  if (days > 0) return `${days}d ${hours}h ${minutes}m`;
  if (hours > 0) return `${hours}h ${String(minutes).padStart(2, "0")}m`;
  return `${minutes}m ${String(secs).padStart(2, "0")}s`;
}

function phaseLabel(phase) {
  return ({
    queued: "queued",
    stopping: "stopping current runtime",
    waiting: "waiting for GPU memory",
    starting: "starting runtime",
  }[phase] || phase || "working");
}

function stateMeta(state) {
  if (state === "serving" || state === "ready") return { cls: "ok", label: "serving" };
  if (state === "starting") return { cls: "warn", label: "starting" };
  if (state === "failed") return { cls: "bad", label: "failed" };
  if (state === "unknown") return { cls: "bad", label: "unknown" };
  return { cls: "neutral", label: state || "stopped" };
}

function errorMessage(error) {
  if (error && error.data) {
    const data = error.data;
    if (typeof data.error === "string") return data.error;
    if (data.error && typeof data.error.message === "string") return data.error.message;
  }
  return error && error.message ? error.message : String(error);
}

async function fetchJSON(path, options) {
  const response = await fetch(path, Object.assign({ cache: "no-store" }, options || {}));
  const data = await response.json().catch(() => ({}));
  if (!response.ok) {
    const error = new Error(
      typeof data.error === "string"
        ? data.error
        : (data.error && data.error.message) || ("HTTP " + response.status)
    );
    error.data = data;
    throw error;
  }
  return data;
}

function isBusy(status) {
  return busy || Boolean(status && status.manager && status.manager.operation);
}

function renderHeader(status) {
  const managerPill = $("#managerPill");
  const activePill = $("#activePill");
  const clock = $("#clock");
  const lastUpdated = $("#lastUpdated");

  if (statusError) {
    managerPill.className = "pill bad";
    managerPill.textContent = "manager unreachable";
    activePill.className = "pill dim";
    activePill.textContent = "unknown";
    clock.textContent = new Date().toLocaleTimeString();
    lastUpdated.textContent = "update failed";
    return;
  }
  if (!status) {
    managerPill.className = "pill warn";
    managerPill.textContent = "connecting…";
    return;
  }

  managerPill.className = "pill ok";
  managerPill.innerHTML = '<span class="dot ok"></span>manager online';
  const operation = status.manager.operation;
  if (operation) {
    activePill.className = "pill warn";
    activePill.textContent = "transition: " + phaseLabel(operation.phase);
  } else if (status.active) {
    activePill.className = "pill accent";
    activePill.textContent = "serving: " + (status.active.profile.display_name || status.active.profile.id);
  } else {
    activePill.className = "pill dim";
    activePill.textContent = "no model serving";
  }
  $("#hostName").textContent = status.host || "nixos-gpu-host";
  $("#version").textContent = status.version || "–";
  $("#serviceTag").textContent = "universal model serving control";
  clock.textContent = new Date().toLocaleTimeString();
  lastUpdated.textContent = "updated " + new Date().toLocaleTimeString();
}

function renderBanner(status) {
  const banner = $("#banner");
  let html = "";
  if (statusError) {
    html = `<div class="banner error"><div class="banner-body">
      <div class="banner-title">Cannot reach model-control</div>
      <div class="banner-detail">${esc(statusError)}</div>
    </div></div>`;
    banner.innerHTML = html;
    return;
  }
  if (actionError) {
    html += `<div class="banner error"><div class="banner-body">
      <div class="banner-title">Action failed</div>
      <div class="banner-detail">${esc(actionError)}</div>
      </div><button type="button" class="ghost" data-dismiss="action">Dismiss</button></div>`;
  }
  if (!status) {
    banner.innerHTML = html;
    return;
  }
  const operation = status.manager.operation;
  if (operation) {
    const title = operation.kind === "stop"
      ? "Stopping the model service"
      : `Switching to ${operation.profile_display || operation.profile || "selected model"}`;
    const detail = `${phaseLabel(operation.phase)} · ${operation.elapsed_s}s elapsed`;
    html += `<div class="banner info"><span class="spinner"></span><div class="banner-body">
      <div class="banner-title">${esc(title)}</div>
      <div class="banner-detail">${esc(detail)}. The unified API returns 503 while the transition is in progress.</div>
    </div></div>`;
  } else if (status.manager.last_error) {
    const error = status.manager.last_error;
    if (dismissedErrorAt !== error.at) {
      const actionName = error.action ? ` (${error.action}${error.profile ? ` ${error.profile}` : ""})` : "";
      html += `<div class="banner error"><div class="banner-body">
        <div class="banner-title">Last operation failed${esc(actionName)}</div>
        <div class="banner-detail">${esc(error.message || "unknown error")}</div>
      </div><button type="button" class="ghost" data-dismiss="error">Dismiss</button></div>`;
    }
  }
  banner.innerHTML = html;
}

function capabilityChips(capabilities) {
  return (capabilities || []).map((item) => `<span class="chip">${esc(item)}</span>`).join("");
}

function renderActive(status) {
  const activeBody = $("#activeBody");
  const activeBadge = $("#activeBadge");
  const operation = status.manager.operation;
  const active = status.active;

  if (operation) {
    activeBadge.innerHTML = '<span class="badge warn"><span class="spinner"></span>transition</span>';
    const title = operation.kind === "stop"
      ? "Stopping the serving runtime"
      : `Starting ${operation.profile_display || operation.profile || "the selected profile"}`;
    activeBody.innerHTML = `<div class="active-card">
      <div class="active-main">
        <div>
          <div class="active-title"><h3>${esc(title)}</h3><span class="badge warn">${esc(phaseLabel(operation.phase))}</span></div>
          <p class="active-desc">The manager is serialising this transition: stop any running runtime, wait for the GPUs to clear, then start and health-check the target profile.</p>
          <p class="active-note">Elapsed: ${operation.elapsed_s}s. Requests to the unified API are answered with 503 until the new model is ready.</p>
        </div>
        <div class="active-actions"><button type="button" class="danger" disabled>Working…</button></div>
      </div>
    </div>`;
    return;
  }

  if (active) {
    const profile = active.profile;
    activeBadge.innerHTML = '<span class="badge ok"><span class="dot ok"></span>healthy</span>';
    const disabled = busy ? " disabled" : "";
    activeBody.innerHTML = `<div class="active-card">
      <div class="active-main">
        <div>
          <div class="active-title">
            <h3>${esc(profile.display_name)}</h3>
            <span class="badge ok">serving</span>
          </div>
          <p class="active-desc">${esc(profile.description)}</p>
          ${profile.note ? `<p class="active-note">${esc(profile.note)}</p>` : ""}
        </div>
        <div class="active-actions">
          <button type="button" class="danger" data-action="stop"${disabled}>Stop serving</button>
        </div>
      </div>
      <div class="meta-strip">
        <span class="meta-chip"><span class="k">model</span><code>${esc(profile.served_name)}</code></span>
        <span class="meta-chip"><span class="k">runtime</span>${esc(profile.runtime_label)}</span>
        <span class="meta-chip"><span class="k">context</span>${esc(profile.context || "–")}</span>
        ${profile.max_streams != null ? `<span class="meta-chip"><span class="k">MoE streams</span>${esc(String(profile.max_streams))} concurrent</span>` : ""}
        <span class="meta-chip"><span class="k">uptime</span>${esc(fmtUptime(active.uptime_s))}</span>
      </div>
      <div class="chips">${capabilityChips(profile.capabilities)}</div>
    </div>`;
    return;
  }

  activeBadge.innerHTML = '<span class="badge neutral">idle</span>';
  const stopMessage = status.manager.last_result && status.manager.last_result.ok && status.manager.last_result.action === "stop"
    ? status.manager.last_result.message
    : "";
  activeBody.innerHTML = `<div class="empty-active">
    <div>
      <div class="big">No model is being served</div>
      <div class="small">${esc(stopMessage || "Pick a profile below to start serving it. The manager stops any other runtime first.")}</div>
      <div class="small" style="margin-top:5px">The unified API returns 503 while nothing is serving.</div>
    </div>
  </div>`;
}

function profileDisplayState(profile, status) {
  if (status.manager.operation) {
    const operation = status.manager.operation;
    if (operation.kind === "stop" && profile.active) return "stopping";
    if (operation.kind !== "stop" && operation.profile === profile.id) return "starting";
  }
  if (profile.active) return "serving";
  return profile.state || "stopped";
}

function groupProfiles(profiles) {
  const groupOrder = [];
  const groups = new Map();
  for (const profile of profiles) {
    const name = profile.group || "Other";
    if (!groups.has(name)) {
      groups.set(name, []);
      groupOrder.push(name);
    }
    groups.get(name).push(profile);
  }
  return groupOrder.map((name) => ({ name, profiles: groups.get(name) }));
}

function profileOptions(profiles) {
  return groupProfiles(profiles).map(({ name, profiles: members }) => `<optgroup label="${esc(name)}">${members.map((profile) => `<option value="${esc(profile.id)}">${esc(profile.display_name)} · ${esc(profile.runtime_label)}</option>`).join("")}</optgroup>`).join("");
}

function renderProfiles(status) {
  const grid = $("#profileGrid");
  const profiles = status.profiles || [];
  $("#profileCount").textContent = `${profiles.length} profile${profiles.length === 1 ? "" : "s"}`;
  const locked = isBusy(status);
  const renderCard = (profile) => {
    const state = profileDisplayState(profile, status);
    const meta = stateMeta(state);
    const transitioning = state === "starting" || state === "stopping";
    const cardClass = ["profile-card", profile.active ? "is-active" : "", transitioning ? "is-transitioning" : ""].join(" ").trim();
    let button;
    if (profile.active) {
      button = `<button type="button" class="secondary" data-action="stop"${locked ? " disabled" : ""}>Stop serving</button>`;
    } else if (state === "starting" || state === "stopping") {
      button = `<button type="button" class="primary" disabled><span class="spinner"></span>${esc(meta.label)}…</button>`;
    } else {
      button = `<button type="button" class="primary" data-action="switch" data-profile="${esc(profile.id)}"${locked ? " disabled" : ""}>Serve this model</button>`;
    }
    return `<article class="${cardClass}">
      <div class="profile-top">
        <span class="runtime-tag">${esc(profile.runtime_label)}</span>
        <span class="badge ${meta.cls}">${esc(meta.label)}</span>
      </div>
      <div class="profile-name">${esc(profile.display_name)}</div>
      <div class="profile-desc">${esc(profile.description)}</div>
      <div class="chips">${capabilityChips(profile.capabilities)}</div>
      <div class="profile-specs">
        <div class="spec-row"><span class="label">model</span><span class="value"><code>${esc(profile.served_name)}</code></span></div>
        <div class="spec-row"><span class="label">runtime</span><span class="value">${esc(profile.runtime)}</span></div>
        <div class="spec-row"><span class="label">context</span><span class="value">${esc(profile.context || "–")}</span></div>
        ${profile.max_streams != null ? `<div class="spec-row"><span class="label">MoE scaling</span><span class="value">${esc(String(profile.max_streams))} concurrent streams</span></div>` : ""}
      </div>
      ${profile.note ? `<div class="profile-note">${esc(profile.note)}</div>` : ""}
      <div class="profile-actions">${button}</div>
    </article>`;
  };
  grid.innerHTML = groupProfiles(profiles).map(({ name, profiles: members }) => `<section class="profile-group">
    <div class="profile-group-head"><h3>${esc(name)}</h3><span class="counter">${members.length}</span></div>
    <div class="card-grid">${members.map(renderCard).join("")}</div>
  </section>`).join("");
}
function renderHardware(status) {
  const gpuGrid = $("#gpuGrid");
  if (status.gpus_error) {
    gpuGrid.innerHTML = `<div class="placeholder">nvidia-smi unavailable: ${esc(status.gpus_error)}</div>`;
  } else if (!status.gpus || !status.gpus.length) {
    gpuGrid.innerHTML = '<div class="placeholder">No GPUs detected.</div>';
  } else {
    gpuGrid.innerHTML = status.gpus.map((gpu) => {
      const pct = gpu.total_mib > 0 ? Math.min(100, (gpu.used_mib / gpu.total_mib) * 100) : 0;
      const barClass = pct > 90 ? "hot" : pct < 55 ? "cold" : "";
      return `<div class="gpu-card">
        <div class="gpu-head"><span class="gpu-name">GPU ${gpu.index} · ${esc(gpu.name)}</span><span class="gpu-util">util ${gpu.util_pct}%</span></div>
        <div class="bar ${barClass}"><span style="width:${pct.toFixed(1)}%"></span></div>
        <div class="gpu-numbers"><span>${fmtMiB(gpu.used_mib)} used</span><span>${fmtMiB(gpu.total_mib - gpu.used_mib)} free / ${fmtMiB(gpu.total_mib)}</span></div>
      </div>`;
    }).join("");
  }
  const memory = status.host_memory || {};
  const usedPct = memory.total ? Math.min(100, (memory.used / memory.total) * 100) : 0;
  $("#hostMemory").innerHTML = `
    <div class="memory-head"><span>Host RAM</span><span>${fmtBytes(memory.used)} used / ${fmtBytes(memory.total)} total · ${fmtBytes(memory.available)} available</span></div>
    <div class="bar"><span style="width:${usedPct.toFixed(1)}%"></span></div>`;
}

function endpointInfo(status) {
  const pathname = window.location.pathname;
  const webapp = pathname.indexOf("/private/") === 0;
  const apiPath = (status.endpoints && status.endpoints.webapp_api_path) || "/api/v1";
  const origin = window.location.origin;
  if (webapp) {
    return {
      webapp: true,
      apiBase: origin + apiPath,
      health: origin + "/api/health",
      control: origin + ((status.endpoints && status.endpoints.webapp_control_path) || "/private/model-control/"),
    };
  }
  const host = window.location.hostname;
  const port = (status.endpoints && status.endpoints.direct_control_port) || 8000;
  const apiPort = (status.endpoints && status.endpoints.direct_api_port) || 8001;
  const baseOrigin = window.location.protocol + "//" + host + ":" + port;
  return {
    webapp: false,
    apiBase: window.location.protocol + "//" + host + ":" + apiPort + "/v1",
    health: window.location.protocol + "//" + host + ":" + apiPort + "/health",
    control: baseOrigin + "/",
  };
}

function renderEndpoints(status) {
  const info = endpointInfo(status);
  const active = status.active;
  const activeName = active ? active.profile.served_name : "—";
  const models = info.apiBase + "/models";
  const copyRow = (label, value) => `<div class="endpoint-row">
    <div class="endpoint-label">${esc(label)}</div>
    <div class="endpoint-value"><code>${esc(value)}</code><button type="button" class="ghost" data-copy="${esc(value)}">copy</button></div>
  </div>`;
  $("#endpointBody").innerHTML = `<div class="endpoint-block">
    ${copyRow("API base", info.apiBase)}
    ${copyRow("Models list", models)}
    ${copyRow("Health", info.health)}
    <div class="endpoint-note">
      Model field: the models list shows every configured model id. Requests must send the <strong>currently active id</strong> (<code>${esc(activeName)}</code>); any other model returns HTTP 400 <code>model_not_running</code>.
    </div>
    <div class="fine">${info.webapp
      ? "Through nixos-webapp-vm: HTTPS only, API key required (Authorization: Bearer &lt;key&gt; in /var/lib/vllm-api-key on the VM). The control panel is behind Authelia."
      : "Direct GPU-host TLS port (self-signed certificate). Trusted LAN only; no API-key gate on this port."
    }</div>
  </div>`;
}

function renderRuntimes(status) {
  const runtimes = Object.values(status.runtimes || {});
  const names = {};
  for (const profile of status.profiles || []) names[profile.id] = profile.display_name || profile.id;
  $("#runtimeGrid").innerHTML = runtimes.map((runtime) => {
    const meta = stateMeta(runtime.state);
    const profileChips = (runtime.profiles || []).map((id) => `<span class="chip">${esc(names[id] || id)}</span>`).join("");
    return `<div class="runtime-card">
      <div class="runtime-head">
        <div><span class="runtime-tag">${esc(runtime.kind)}</span> <strong>${esc(runtime.label)}</strong></div>
        <span class="badge ${meta.cls}">${esc(meta.label)}</span>
      </div>
      <div class="runtime-desc">${esc(runtime.description)}</div>
      <div class="runtime-detail">${runtime.detail ? esc(runtime.detail) : "no details"}</div>
      <div class="runtime-profiles">${profileChips}</div>
    </div>`;
  }).join("");
}

function ensureLogSelect(status) {
  const select = $("#logSelect");
  const profiles = status.profiles || [];
  const ids = profiles.map((profile) => profile.id);
  const key = ids.join("|");
  if (!logProfile || ids.indexOf(logProfile) === -1) {
    if (status.active && status.active.profile) logProfile = status.active.profile.id;
    else if (status.manager && status.manager.desired_profile && ids.indexOf(status.manager.desired_profile) !== -1) logProfile = status.manager.desired_profile;
    else if (status.default_profile && ids.indexOf(status.default_profile) !== -1) logProfile = status.default_profile;
    else if (ids.length) logProfile = ids[0];
  }
  if (key !== lastLogOptionsKey) {
    lastLogOptionsKey = key;
    select.innerHTML = profileOptions(profiles);
  }
  if (logProfile) select.value = logProfile;
}

async function refreshLogs(force) {
  if (logLoading || !logProfile) return;
  if (!force && document.hidden) return;
  logLoading = true;
  try {
    const data = await fetchJSON(`api/logs?profile=${encodeURIComponent(logProfile)}&lines=200`);
    const view = $("#logView");
    const text = data.log || "(empty log)";
    $("#logSource").textContent = (data.profile || logProfile) + " · " + (data.source || "log");
    if (text !== lastLogText) {
      lastLogText = text;
      view.textContent = text;
      view.scrollTop = view.scrollHeight;
    }
    $("#logUpdated").textContent = "updated " + new Date().toLocaleTimeString();
  } catch (error) {
    $("#logSource").textContent = "log error";
    $("#logView").textContent = "failed to read logs: " + errorMessage(error);
    lastLogText = "";
  } finally {
    logLoading = false;
  }
}

function render() {
  const status = currentStatus;
  renderHeader(status);
  renderBanner(status);
  if (!status) return;
  renderActive(status);
  renderProfiles(status);
  renderHardware(status);
  renderEndpoints(status);
  renderRuntimes(status);
  ensureLogSelect(status);
}

async function refreshStatus() {
  if (refreshing) return;
  refreshing = true;
  try {
    const data = await fetchJSON("api/status");
    currentStatus = data;
    if (statusError) statusError = null;
  } catch (error) {
    statusError = errorMessage(error);
  } finally {
    refreshing = false;
    render();
    if (!logRefreshTimer) {
      refreshLogs(true);
      logRefreshTimer = setInterval(() => refreshLogs(false), 3000);
    }
  }
}

async function runAction(action, profileId) {
  if (busy) return;
  const status = currentStatus;
  if (status && status.manager && status.manager.operation) return;
  let label = profileId;
  let prompt = "";
  if (action === "stop") {
    prompt = "Stop serving the current model?\n\nThe unified API will return 503 until another profile is started.";
  } else {
    label = profileId;
    if (status) {
      const profile = (status.profiles || []).find((item) => item.id === profileId);
      if (profile) label = profile.display_name;
    }
    prompt = `Serve "${label}"?\n\nAny currently running runtime will be stopped first, then ${label} will start and wait for its health check.`;
  }
  if (!window.confirm(prompt)) return;
  busy = true;
  actionError = null;
  dismissedErrorAt = null;
  render();
  try {
    const body = action === "stop" ? {} : { profile: profileId };
    await fetchJSON(`api/${action}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    });
  } catch (error) {
    actionError = errorMessage(error);
  } finally {
    busy = false;
    await refreshStatus();
  }
}

document.addEventListener("click", (event) => {
  const target = event.target instanceof Element ? event.target : null;
  if (!target) return;
  const dismiss = target.closest("[data-dismiss]");
  if (dismiss) {
    const kind = dismiss.getAttribute("data-dismiss");
    if (kind === "action") actionError = null;
    if (kind === "error" && currentStatus && currentStatus.manager.last_error) {
      dismissedErrorAt = currentStatus.manager.last_error.at;
    }
    render();
    return;
  }
  const copyButton = target.closest("[data-copy]");
  if (copyButton) {
    const text = copyButton.getAttribute("data-copy") || "";
    const original = copyButton.textContent;
    const done = () => {
      copyButton.textContent = "copied";
      setTimeout(() => { copyButton.textContent = original; }, 1300);
    };
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(done).catch(() => {});
    } else {
      const area = document.createElement("textarea");
      area.value = text;
      area.style.position = "fixed";
      area.style.opacity = "0";
      document.body.appendChild(area);
      area.select();
      try { document.execCommand("copy"); done(); } catch (_error) { /* ignore */ }
      document.body.removeChild(area);
    }
    return;
  }
  const button = target.closest("button[data-action]");
  if (!button || button.disabled) return;
  const action = button.getAttribute("data-action");
  const profileId = button.getAttribute("data-profile");
  runAction(action, profileId);
});

$("#logSelect").addEventListener("change", (event) => {
  logProfile = event.target.value;
  lastLogText = "";
  refreshLogs(true);
});
$("#logRefresh").addEventListener("click", () => {
  lastLogText = "";
  refreshLogs(true);
});

refreshStatus();
setInterval(refreshStatus, 2000);
