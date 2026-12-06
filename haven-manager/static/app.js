(() => {
  const state = {
    devices: [],
    selectedId: null,
    health: {},
    versions: [],
    currentVersion: null,
    busy: false,
  };

  const $ = (id) => document.getElementById(id);
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));

  async function api(path, opts = {}) {
    const res = await fetch(path, {
      headers: { 'Content-Type': 'application/json', ...(opts.headers || {}) },
      ...opts,
    });
    const text = await res.text();
    let data = null;
    try { data = text ? JSON.parse(text) : null; } catch { data = { raw: text }; }
    if (!res.ok) {
      const msg = (data && (data.error || data.stderr || data.stdout)) || res.statusText || 'Request failed';
      throw new Error(msg);
    }
    return data;
  }

  function toast(msg, type = 'ok') {
    const el = document.createElement('div');
    el.className = `toast ${type === 'err' ? 'err' : 'ok'}`;
    el.textContent = msg;
    $('toasts').appendChild(el);
    setTimeout(() => { el.remove(); }, 3600);
  }

  function selectedDevice() {
    return state.devices.find(d => d.id === state.selectedId) || null;
  }

  function fmtTime(iso) {
    if (!iso) return 'never';
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return iso;
    return d.toLocaleString();
  }

  function fmtSeconds(value) {
    if (value == null || value === '') return '—';
    const n = Number(value);
    if (!Number.isFinite(n) || n < 0) return '—';
    if (n === 0) return 'never';
    if (n % 60 === 0) return `${n / 60} min`;
    return `${n}s`;
  }

  function healthDot(id) {
    const h = state.health[id];
    if (!h) return 'unknown';
    return h.online ? 'online' : 'offline';
  }

  function setBusy(busy) {
    state.busy = busy;
    document.body.style.cursor = busy ? 'progress' : '';
  }

  function renderStats() {
    const total = state.devices.length;
    let online = 0, offline = 0;
    for (const d of state.devices) {
      const h = state.health[d.id];
      if (h && h.online) online++;
      else if (h && !h.online) offline++;
    }
    $('stat-total').textContent = total;
    $('stat-online').textContent = online;
    $('stat-offline').textContent = offline;
    $('stat-versions').textContent = state.selectedId ? state.versions.length : state.devices.length ? '-' : '0';
    $('device-count').textContent = `${total} device${total === 1 ? '' : 's'}`;

    const pill = $('global-health');
    if (!total) {
      pill.className = 'health-pill unknown'; pill.textContent = 'No devices';
    } else if (online === total) {
      pill.className = 'health-pill ok'; pill.textContent = `All online (${online}/${total})`;
    } else if (online === 0 && offline > 0) {
      pill.className = 'health-pill bad'; pill.textContent = `All offline (0/${total})`;
    } else {
      pill.className = 'health-pill unknown'; pill.textContent = `${online}/${total} online`;
    }
  }

  function renderDeviceList() {
    const list = $('device-list');
    if (!state.devices.length) {
      list.innerHTML = `<div class="empty-state small"><div class="empty-title">No devices</div><div class="empty-text">Add a TSW panel to get started.</div></div>`;
      return;
    }
    list.innerHTML = state.devices.map(d => {
      const active = d.id === state.selectedId ? 'active' : '';
      const h = state.health[d.id];
      const meta = h ? (h.online ? `Online · ${h.latency_ms}ms` : `Offline · ${h.error || 'no response'}`) : `${d.host} · ${d.model}`;
      return `
        <button class="device-item ${active}" data-select="${esc(d.id)}">
          <span class="dot ${healthDot(d.id)}"></span>
          <div class="device-item-main">
            <div class="device-item-name">${esc(d.name)}</div>
            <div class="device-item-meta">${esc(meta)}</div>
          </div>
          <span class="device-item-pill">${esc(d.model)}</span>
        </button>`;
    }).join('');

    list.querySelectorAll('[data-select]').forEach(el => {
      el.addEventListener('click', () => selectDevice(el.getAttribute('data-select')));
    });
  }

  function renderDetail() {
    const d = selectedDevice();
    const body = $('detail-body');
    const actions = $('detail-actions');
    if (!d) {
      $('page-title').textContent = 'Devices';
      $('page-sub').textContent = 'Manage HAven configs across panels.';
      $('detail-sub').textContent = 'Select a device to manage its config.';
      actions.style.display = 'none';
      body.className = 'empty-state';
      body.innerHTML = `
        <div class="empty-icon">▣</div>
        <div class="empty-title">No device selected</div>
        <div class="empty-text">Add a panel to track its health, open its dashboard, and manage config versions.</div>
        <button class="btn btn-primary" id="btn-add-empty2">Add device</button>`;
      $('btn-add-empty2').addEventListener('click', openAddModal);
      return;
    }
    const h = state.health[d.id];
    const online = h && h.online;
    const statusLabel = h ? (online ? 'Online' : 'Offline') : 'Unknown';
    const url = `http://${d.host}:${d.web_port}/index.html?device=${encodeURIComponent(d.device_name)}`;
    $('page-title').textContent = d.name;
    $('page-sub').textContent = `${d.host} · ${d.model} · ${d.device_name}`;
    $('detail-sub').textContent = `Manage config and health for ${d.host}.`;
    actions.style.display = 'flex';
    body.className = 'detail-body';
    body.innerHTML = `
      <div class="detail-grid">
        <div>
          <div class="kv">
            <div class="k">Name</div><div class="v">${esc(d.name)}</div>
            <div class="k">Host</div><div class="v mono">${esc(d.host)}</div>
            <div class="k">Model</div><div class="v">${esc(d.model)}</div>
            <div class="k">Device config</div><div class="v mono">${esc(d.device_name)}.json</div>
            <div class="k">SSH</div><div class="v mono">${esc(d.ssh_user)}@${esc(d.host)}:${esc(d.ssh_port)}</div>
            <div class="k">SSH auth</div><div class="v">${d.ssh_password ? 'Stored password' : 'SSH key / prompt'}</div>
            <div class="k">HA URL</div><div class="v mono">${esc(d.ha_url || '—')}</div>
            <div class="k">HA token</div><div class="v">${d.ha_token ? 'Stored' : '—'}</div>
            <div class="k">Dim / sleep</div><div class="v">${esc(fmtSeconds(d.dim_after ?? 60))} / ${esc(fmtSeconds(d.off_after ?? 600))}</div>
            <div class="k">Notes</div><div class="v">${esc(d.notes || '—')}</div>
            <div class="k">Updated</div><div class="v">${esc(fmtTime(d.updated_at))}</div>
          </div>
        </div>
        <div class="status-card">
          <div class="status-big"><span class="dot ${healthDot(d.id)}"></span>${statusLabel}</div>
          <div class="status-meta">
            <div><strong>Last check:</strong> ${esc(h ? fmtTime(h.checked_at) : 'never')}</div>
            <div><strong>Latency:</strong> ${esc(h && h.latency_ms != null ? h.latency_ms + ' ms' : '—')}</div>
            <div><strong>HTTP:</strong> ${esc(h && h.status_code ? String(h.status_code) : '—')}</div>
            <div><strong>Detail:</strong> ${esc(h && h.error ? h.error : (online ? 'Dashboard reachable' : 'No response yet'))}</div>
          </div>
          <div class="status-url"><a href="${esc(url)}" target="_blank" rel="noopener">${esc(url)}</a></div>
        </div>
      </div>`;
  }

  function renderVersions() {
    const d = selectedDevice();
    const body = $('versions-body');
    const actions = $('version-actions');
    if (!d) {
      actions.style.display = 'none';
      $('versions-sub').textContent = 'Snapshots for the selected device.';
      body.className = 'empty-state small';
      body.innerHTML = `<div class="empty-title">No device selected</div><div class="empty-text">Select a device to view its config versions.</div>`;
      return;
    }
    actions.style.display = 'flex';
    $('versions-sub').textContent = `Snapshots for ${d.name}. Current is the version deployed on the panel.`;
    if (!state.versions.length) {
      body.className = 'empty-state small';
      body.innerHTML = `<div class="empty-title">No versions yet</div><div class="empty-text">Pull the live config from the panel or save a local snapshot.</div>`;
      return;
    }
    body.className = 'versions-list';
    body.innerHTML = state.versions.map(v => {
      const current = v.id === state.currentVersion;
      const s = v.summary || {};
      const summary = [s.width && s.height ? `${s.width}×${s.height}` : null, s.pages != null ? `${s.pages} pages` : null, s.widgets != null ? `${s.widgets} widgets` : null].filter(Boolean).join(' · ');
      return `
        <div class="version-item ${current ? 'current' : ''}">
          <div class="version-main">
            <div class="version-title">
              <span>${esc(v.label || 'snapshot')}</span>
              ${current ? '<span class="badge">Current</span>' : ''}
            </div>
            <div class="version-meta">
              <div>${esc(fmtTime(v.created_at))}</div>
              <div class="mono">${esc(v.id)}</div>
              <div>${esc(summary || 'Config snapshot')}</div>
            </div>
          </div>
          <div class="version-actions">
            <button class="btn btn-ghost btn-small" data-vview="${esc(v.id)}">View</button>
            ${!current ? `<button class="btn btn-ghost btn-small" data-vcurrent="${esc(v.id)}">Set current</button>` : ''}
            <button class="btn btn-primary btn-small" data-vupload="${esc(v.id)}">Upload</button>
            <button class="btn btn-danger btn-small" data-vdelete="${esc(v.id)}">Delete</button>
          </div>
        </div>`;
    }).join('');

    body.querySelectorAll('[data-vview]').forEach(el => el.addEventListener('click', () => viewVersion(el.getAttribute('data-vview'))));
    body.querySelectorAll('[data-vcurrent]').forEach(el => el.addEventListener('click', () => setCurrentVersion(el.getAttribute('data-vcurrent'))));
    body.querySelectorAll('[data-vupload]').forEach(el => el.addEventListener('click', () => uploadVersion(el.getAttribute('data-vupload'))));
    body.querySelectorAll('[data-vdelete]').forEach(el => el.addEventListener('click', () => deleteVersion(el.getAttribute('data-vdelete'))));
  }

  function openModal({ title, sub = '', body, foot = '', narrow = false }) {
    $('modal-title').textContent = title;
    $('modal-sub').textContent = sub;
    $('modal-body').innerHTML = body;
    $('modal-foot').innerHTML = foot;
    $('modal').classList.add('show');
    $('modal').querySelector('.modal-card').classList.toggle('narrow', !!narrow);
  }
  function closeModal() { $('modal').classList.remove('show'); }

  function deviceForm(d = {}) {
    return `
      <div class="field"><label>Name</label><input id="f-name" value="${esc(d.name || '')}" placeholder="Kitchen Panel"></div>
      <div class="field-row">
        <div class="field"><label>Host / IP</label><input id="f-host" value="${esc(d.host || '')}" placeholder="192.168.10.10"></div>
        <div class="field"><label>Model</label>
          <select id="f-model">
            <option value="tsw760" ${d.model === 'tsw760' ? 'selected' : ''}>TSW-760 (1024×600)</option>
            <option value="tsw1060" ${d.model === 'tsw1060' ? 'selected' : ''}>TSW-1060 (1280×800)</option>
            <option value="other" ${d.model === 'other' ? 'selected' : ''}>Other</option>
          </select>
        </div>
      </div>
      <div class="field-row">
        <div class="field"><label>HAven device name</label><input id="f-device-name" value="${esc(d.device_name || d.model || 'tsw760')}" placeholder="tsw760"><div class="help">Used as <span class="mono">/srv/haven/devices/&lt;name&gt;.json</span> and in the dashboard URL.</div></div>
        <div class="field"><label>Dashboard port</label><input id="f-web-port" type="number" value="${esc(d.web_port || 8124)}"></div>
      </div>
      <div class="field-row">
        <div class="field"><label>SSH user</label><input id="f-ssh-user" value="${esc(d.ssh_user || 'tsw')}"></div>
        <div class="field"><label>SSH port</label><input id="f-ssh-port" type="number" value="${esc(d.ssh_port || 22)}"></div>
      </div>
      <div class="field"><label>SSH password</label><input id="f-ssh-password" type="password" value="${esc(d.ssh_password || '')}" placeholder="Leave blank to use SSH keys"><div class="help">Stored locally and used automatically by pull, upload and set current.</div></div>
      <div class="field"><label>Home Assistant URL (optional)</label><input id="f-ha-url" value="${esc(d.ha_url || '')}" placeholder="http://192.168.20.130:8123"></div>
      <div class="field"><label>Home Assistant token</label><input id="f-ha-token" type="password" value="${esc(d.ha_token || '')}" placeholder="Long-lived access token"><div class="help">Injected into deployed configs as <span class="mono">device.ha_token</span>.</div></div>
      <div class="field"><label>Notes</label><input id="f-notes" value="${esc(d.notes || '')}" placeholder="Location / purpose"></div>
      <div class="form-error" id="form-error"></div>`;
  }

  function readDeviceForm() {
    return {
      name: $('f-name').value.trim(),
      host: $('f-host').value.trim(),
      model: $('f-model').value,
      device_name: $('f-device-name').value.trim(),
      web_port: Number($('f-web-port').value || 8124),
      ssh_user: $('f-ssh-user').value.trim(),
      ssh_port: Number($('f-ssh-port').value || 22),
      ssh_password: $('f-ssh-password').value,
      ha_url: $('f-ha-url').value.trim(),
      ha_token: $('f-ha-token').value,
      notes: $('f-notes').value.trim(),
    };
  }

  function openAddModal() {
    openModal({
      title: 'Add device',
      sub: 'Register a Crestron panel running the HAven dashboard.',
      body: deviceForm({ model: 'tsw760', device_name: 'tsw760', web_port: 8124, ssh_user: 'tsw', ssh_port: 22 }),
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-save">Add device</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-save').onclick = async () => {
      try {
        const payload = readDeviceForm();
        const data = await api('/api/devices', { method: 'POST', body: JSON.stringify(payload) });
        state.devices.push(data.device);
        state.selectedId = data.device.id;
        closeModal();
        renderAll();
        toast('Device added');
        checkHealth(data.device.id);
      } catch (e) { $('form-error').textContent = e.message; }
    };
  }

  function openEditModal() {
    const d = selectedDevice(); if (!d) return;
    openModal({
      title: 'Edit device',
      sub: `Update connection details for ${d.name}.`,
      body: deviceForm(d),
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-save">Save changes</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-save').onclick = async () => {
      try {
        const payload = readDeviceForm();
        const data = await api(`/api/devices/${d.id}`, { method: 'PUT', body: JSON.stringify(payload) });
        state.devices = state.devices.map(x => x.id === d.id ? data.device : x);
        closeModal();
        renderAll();
        toast('Device updated');
        checkHealth(d.id);
      } catch (e) { $('form-error').textContent = e.message; }
    };
  }

  async function loadDevices() {
    const data = await api('/api/devices');
    state.devices = data.devices || [];
    if (!state.selectedId || !state.devices.find(d => d.id === state.selectedId)) {
      state.selectedId = state.devices[0] ? state.devices[0].id : null;
    }
  }

  async function loadVersions(deviceId) {
    if (!deviceId) { state.versions = []; state.currentVersion = null; return; }
    const data = await api(`/api/devices/${deviceId}/versions`);
    state.versions = data.versions || [];
    state.currentVersion = data.current || null;
  }

  async function selectDevice(id) {
    state.selectedId = id;
    renderAll();
    await loadVersions(id);
    renderStats();
    renderVersions();
    checkHealth(id);
  }

  async function checkHealth(id) {
    try {
      const data = await api(`/api/devices/${id}/health`);
      state.health[id] = data.health;
    } catch (e) {
      state.health[id] = { online: false, error: e.message, checked_at: new Date().toISOString(), latency_ms: null, status_code: null };
    }
    renderDeviceList();
    renderDetail();
    renderStats();
  }

  async function checkAllHealth() {
    try {
      const data = await api('/api/health');
      state.health = { ...state.health, ...(data.health || {}) };
    } catch (e) {
      toast(`Health check failed: ${e.message}`, 'err');
    }
    renderDeviceList();
    renderDetail();
    renderStats();
  }

  async function pullFromDevice() {
    const d = selectedDevice(); if (!d) return;
    openModal({
      title: 'Pull config from device',
      sub: `Fetch /srv/haven/devices/${d.device_name}.json from ${d.host} over SSH.`,
      body: `
        <div class="field"><label>Version label</label><input id="v-label" value="Pulled from ${esc(d.name)}"></div>
        <div class="help">Uses the device's configured SSH user/host/port and stored SSH password (or SSH keys).</div>
        <div class="form-error" id="form-error"></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-pull">Pull & save</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-pull').onclick = async () => {
      $('m-pull').disabled = true; $('m-pull').textContent = 'Pulling…';
      try {
        const remote = await api(`/api/devices/${d.id}/remote-config`);
        const label = $('v-label').value.trim() || `Pulled from ${d.name}`;
        await api(`/api/devices/${d.id}/versions`, { method: 'POST', body: JSON.stringify({ label, config: remote.config }) });
        closeModal();
        await loadVersions(d.id);
        renderStats(); renderVersions();
        toast('Config pulled and saved as a version');
      } catch (e) {
        $('form-error').textContent = e.message;
        $('m-pull').disabled = false; $('m-pull').textContent = 'Pull & save';
      }
    };
  }

  function openSnapshotModal() {
    const d = selectedDevice(); if (!d) return;
    const template = {
      version: "1.0",
      device: { name: d.model.toUpperCase(), canvas: { width: d.model === 'tsw1060' ? 1280 : 1024, height: d.model === 'tsw1060' ? 800 : 600 }, default_page: 1, return_to_default: 0, ha_url: d.ha_url || "http://192.168.20.130:8123" },
      theme: { style: "home-assistant", colors: { background: "#111418", surface: "#1c1f24", surface2: "#2a2f36", primary: "#4fc3f7", warning: "#ffb74d", danger: "#ef5350", text: "#e1e1e1", text_dim: "#c7c7c7", text_muted: "#9b9b9b", icon_inactive: "#6f6f6f" }, font_size: 16 },
      pages: [ { id: 1, label: "Home", widgets: [] } ]
    };
    openModal({
      title: 'New config snapshot',
      sub: `Save a JSON config version for ${d.name}.`,
      body: `
        <div class="field"><label>Label</label><input id="v-label" value="Manual snapshot"></div>
        <div class="field"><label>Config JSON</label><textarea id="v-config">${esc(JSON.stringify(template, null, 2))}</textarea><div class="help">Paste a HAven device config JSON. It will be validated by the server when saved.</div></div>
        <div class="form-error" id="form-error"></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-save">Save version</button>`,
    });
    $('m-cancel').onclick = closeModal;
    $('m-save').onclick = async () => {
      try {
        const label = $('v-label').value.trim() || 'Manual snapshot';
        const config = JSON.parse($('v-config').value);
        await api(`/api/devices/${d.id}/versions`, { method: 'POST', body: JSON.stringify({ label, config }) });
        closeModal();
        await loadVersions(d.id);
        renderStats(); renderVersions();
        toast('Version saved');
      } catch (e) { $('form-error').textContent = e.message; }
    };
  }

  function openUploadConfigModal() {
    const d = selectedDevice(); if (!d) return;
    openModal({
      title: 'Upload new config',
      sub: `Import a config JSON file for ${d.name}, save it as a version, and optionally deploy it.`,
      body: `
        <div class="field"><label>Config file (.json)</label><input id="u-file" type="file" accept=".json,application/json"><div class="help">Select a HAven device config JSON from your computer.</div></div>
        <div class="field"><label>Label</label><input id="v-label" value="Uploaded config"></div>
        <div class="field"><label>Config JSON</label><textarea id="v-config" placeholder="Select a file or paste JSON here..."></textarea><div class="help">You can review/edit the JSON before saving or uploading.</div></div>
        ${d.ssh_password ? '' : `<div class="field"><label>SSH/sudo password (optional)</label><input id="u-pass" type="password" placeholder="Leave blank to use SSH keys"></div>`}
        <div class="form-error" id="form-error"></div>
        <div id="upload-log" style="display:none;margin-top:14px"><label class="muted" style="display:block;font-size:12px;font-weight:700;margin-bottom:7px">Output</label><pre class="log" id="upload-log-text"></pre></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-ghost" id="m-save">Save version</button><button class="btn btn-primary" id="m-save-upload">Save & upload</button>`,
    });
    $('m-cancel').onclick = closeModal;

    $('u-file').addEventListener('change', async (e) => {
      const file = e.target.files && e.target.files[0];
      if (!file) return;
      try {
        const text = await file.text();
        $('v-config').value = text;
        const base = file.name.replace(/\.json$/i, '') || 'Uploaded config';
        if (!$('v-label').dataset.touched) $('v-label').value = base;
        JSON.parse(text);
        $('form-error').textContent = '';
      } catch (err) {
        $('form-error').textContent = 'Selected file is not valid JSON: ' + err.message;
      }
    });
    $('v-label').addEventListener('input', () => { $('v-label').dataset.touched = '1'; });

    async function saveNewVersion() {
      const label = $('v-label').value.trim() || 'Uploaded config';
      const config = JSON.parse($('v-config').value);
      const data = await api(`/api/devices/${d.id}/versions`, { method: 'POST', body: JSON.stringify({ label, config }) });
      await loadVersions(d.id);
      renderStats(); renderVersions();
      return data.version;
    }

    $('m-save').onclick = async () => {
      try {
        $('form-error').textContent = '';
        await saveNewVersion();
        closeModal();
        toast('Config version saved');
      } catch (e) { $('form-error').textContent = e.message; }
    };

    $('m-save-upload').onclick = async () => {
      const btn = $('m-save-upload');
      btn.disabled = true; btn.textContent = 'Uploading…';
      $('form-error').textContent = '';
      try {
        const version = await saveNewVersion();
        const password = d.ssh_password ? '' : $('u-pass').value;
        const res = await api(`/api/devices/${d.id}/versions/${version.id}/upload`, { method: 'POST', body: JSON.stringify({ password }) });
        $('upload-log').style.display = 'block';
        $('upload-log-text').textContent = (res.stdout || '') + (res.stderr ? '\n' + res.stderr : '');
        btn.textContent = 'Uploaded';
        await loadVersions(d.id);
        renderStats(); renderVersions();
        toast('Config uploaded, stored on the panel and switched');
        checkHealth(d.id);
      } catch (e) {
        $('form-error').textContent = e.message;
        btn.disabled = false; btn.textContent = 'Save & upload';
      }
    };
  }

  async function viewVersion(versionId) {
    const d = selectedDevice(); if (!d) return;
    try {
      const data = await api(`/api/devices/${d.id}/versions/${versionId}`);
      const v = state.versions.find(x => x.id === versionId);
      openModal({
        title: v ? v.label : 'Config version',
        sub: `${versionId}`,
        body: `<div class="field"><label>Config JSON</label><textarea id="v-config">${esc(JSON.stringify(data.config, null, 2))}</textarea></div><div class="form-error" id="form-error"></div>`,
        foot: `<button class="btn btn-ghost" id="m-cancel">Close</button><button class="btn btn-ghost" id="m-copy">Copy JSON</button><button class="btn btn-primary" id="m-saveas">Save as new version</button>`,
      });
      $('m-cancel').onclick = closeModal;
      $('m-copy').onclick = async () => { await navigator.clipboard.writeText($('v-config').value); toast('JSON copied'); };
      $('m-saveas').onclick = async () => {
        try {
          const config = JSON.parse($('v-config').value);
          const label = `${v ? v.label : 'Version'} (edited)`;
          await api(`/api/devices/${d.id}/versions`, { method: 'POST', body: JSON.stringify({ label, config }) });
          closeModal();
          await loadVersions(d.id);
          renderStats(); renderVersions();
          toast('Saved as new version');
        } catch (e) { $('form-error').textContent = e.message; }
      };
    } catch (e) { toast(e.message, 'err'); }
  }

  async function deployCurrentVersion(versionId, password = '') {
    const d = selectedDevice(); if (!d) return null;
    const body = password ? JSON.stringify({ password }) : '{}';
    const res = await api(`/api/devices/${d.id}/versions/${versionId}/current`, { method: 'POST', body });
    await loadVersions(d.id);
    renderVersions(); renderStats();
    toast(res.cached ? 'Config switched using the copy stored on the panel' : 'Config uploaded, stored on the panel and switched');
    checkHealth(d.id);
    return res;
  }

  function openSetCurrentModal(versionId, error = '') {
    const d = selectedDevice(); if (!d) return;
    const v = state.versions.find(x => x.id === versionId);
    openModal({
      title: 'Switch config on panel',
      sub: `Deploy "${v ? v.label : versionId}" to ${d.name}. It is stored on the panel once and reused for future switches.`,
      body: `
        <div class="status-meta" style="margin-top:0">
          <div><strong>Target:</strong> ${esc(d.ssh_user)}@${esc(d.host)}:${esc(d.ssh_port)}</div>
          <div><strong>Active config:</strong> /srv/haven/devices/${esc(d.device_name)}.json</div>
          <div><strong>Panel copy:</strong> /srv/haven/configs/${esc(d.device_name)}/${esc(versionId)}.json</div>
        </div>
        ${d.ssh_password ? '' : `<div class="field" style="margin-top:16px"><label>SSH/sudo password (optional)</label><input id="u-pass" type="password" placeholder="Leave blank to use SSH keys"></div>`}
        <div class="help">If this version is already stored on the panel, only the local copy is activated and the kiosk is reloaded.</div>
        <div class="form-error" id="form-error">${esc(error)}</div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-switch">Switch config</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-switch').onclick = async () => {
      const btn = $('m-switch');
      btn.disabled = true; btn.textContent = 'Switching…';
      $('form-error').textContent = '';
      try {
        await deployCurrentVersion(versionId, d.ssh_password ? '' : $('u-pass').value);
        closeModal();
      } catch (e) {
        $('form-error').textContent = e.message;
        btn.disabled = false; btn.textContent = 'Switch config';
      }
    };
  }

  async function setCurrentVersion(versionId) {
    const d = selectedDevice(); if (!d || state.busy) return;
    setBusy(true);
    try {
      await deployCurrentVersion(versionId);
    } catch (e) {
      if (d.ssh_password) {
        toast(`Could not switch config: ${e.message}`, 'err');
      } else {
        // No saved password, so offer a password prompt for the retry.
        openSetCurrentModal(versionId, e.message);
      }
    } finally {
      setBusy(false);
    }
  }

  async function deleteVersion(versionId) {
    const d = selectedDevice(); if (!d) return;
    const v = state.versions.find(x => x.id === versionId);
    if (!confirm(`Delete version "${v ? v.label : versionId}"?`)) return;
    await api(`/api/devices/${d.id}/versions/${versionId}`, { method: 'DELETE' });
    await loadVersions(d.id);
    renderStats(); renderVersions();
    toast('Version deleted');
  }

  async function uploadVersion(versionId) {
    const d = selectedDevice(); if (!d) return;
    const v = state.versions.find(x => x.id === versionId);
    openModal({
      title: 'Upload config to device',
      sub: `Upload "${v ? v.label : versionId}" to ${d.name}, store a copy on the panel, and reload the kiosk.`,
      body: `
        <div class="status-meta" style="margin-top:0">
          <div><strong>Target:</strong> ${esc(d.ssh_user)}@${esc(d.host)}:${esc(d.ssh_port)}</div>
          <div><strong>Config:</strong> /srv/haven/devices/${esc(d.device_name)}.json</div>
        </div>
        ${d.ssh_password ? '' : `<div class="field" style="margin-top:16px"><label>SSH/sudo password (optional)</label><input id="u-pass" type="password" placeholder="Leave blank to use SSH keys"></div>`}
        <div class="help">Uses <span class="mono">upload_haven_config.sh</span> locally.${d.ssh_password ? ' The saved SSH password is used automatically.' : ''}</div>
        <div class="form-error" id="form-error"></div>
        <div id="upload-log" style="display:none;margin-top:14px"><label class="muted" style="display:block;font-size:12px;font-weight:700;margin-bottom:7px">Output</label><pre class="log" id="upload-log-text"></pre></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-upload">Upload</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-upload').onclick = async () => {
      $('m-upload').disabled = true; $('m-upload').textContent = 'Uploading…';
      $('form-error').textContent = '';
      try {
        const password = d.ssh_password ? '' : $('u-pass').value;
        const res = await api(`/api/devices/${d.id}/versions/${versionId}/upload`, { method: 'POST', body: JSON.stringify({ password }) });
        $('upload-log').style.display = 'block';
        $('upload-log-text').textContent = (res.stdout || '') + (res.stderr ? '\n' + res.stderr : '');
        $('m-upload').textContent = 'Uploaded';
        await loadVersions(d.id);
        renderStats(); renderVersions();
        toast('Config uploaded, stored on the panel and switched');
        checkHealth(d.id);
      } catch (e) {
        $('form-error').textContent = e.message;
        $('m-upload').disabled = false; $('m-upload').textContent = 'Upload';
      }
    };
  }

  async function deleteDevice() {
    const d = selectedDevice(); if (!d) return;
    if (!confirm(`Delete device "${d.name}"? Saved versions remain on disk.`)) return;
    await api(`/api/devices/${d.id}`, { method: 'DELETE' });
    state.devices = state.devices.filter(x => x.id !== d.id);
    delete state.health[d.id];
    state.selectedId = state.devices[0] ? state.devices[0].id : null;
    await loadVersions(state.selectedId);
    renderAll();
    toast('Device deleted');
  }

  async function openDisplayModal() {
    const d = selectedDevice(); if (!d) return;
    const localDim = Number.isFinite(Number(d.dim_after)) ? Number(d.dim_after) : 60;
    const localOff = Number.isFinite(Number(d.off_after)) ? Number(d.off_after) : 600;
    openModal({
      title: 'Screen timeouts',
      sub: `Set the dim and sleep timers for ${d.name}.`,
      body: `
        <div class="status-meta" style="margin-top:0">
          <div><strong>Target:</strong> ${esc(d.ssh_user)}@${esc(d.host)}:${esc(d.ssh_port)}</div>
          <div><strong>Settings:</strong> /etc/default/tsw-backlight</div>
        </div>
        <div class="field-row" style="margin-top:16px">
          <div class="field"><label>Dim after (seconds)</label><input id="d-dim" type="number" min="0" max="86400" step="1" value="${localDim}"><div class="help">0 = never · 60 = 1 minute</div></div>
          <div class="field"><label>Sleep after (seconds)</label><input id="d-off" type="number" min="0" max="86400" step="1" value="${localOff}"><div class="help">0 = never · 600 = 10 minutes</div></div>
        </div>
        ${d.ssh_password ? '' : `<div class="field"><label>SSH/sudo password (optional)</label><input id="u-pass" type="password" placeholder="Leave blank to use SSH keys"></div>`}
        <div class="help" id="display-source">Reading current values from the panel…</div>
        <div class="form-error" id="form-error"></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-primary" id="m-apply">Apply timers</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    const dimInput = $('d-dim');
    const offInput = $('d-off');
    const initial = [dimInput.value, offInput.value];
    try {
      const data = await api(`/api/devices/${d.id}/display`);
      const src = $('display-source');
      if ($('modal').classList.contains('show') && data && data.display) {
        if (dimInput.value === initial[0] && offInput.value === initial[1]) {
          dimInput.value = data.display.dim_after;
          offInput.value = data.display.off_after;
        }
        if (data.source === 'panel') {
          d.dim_after = data.display.dim_after;
          d.off_after = data.display.off_after;
          if (src) src.textContent = 'Loaded the current values from the panel.';
          renderAll();
        } else if (src) {
          src.textContent = `Using saved values — could not read the panel: ${data.warning || 'unreachable'}`;
        }
      }
    } catch (e) {
      const src = $('display-source');
      if (src) src.textContent = `Using saved values — could not read the panel: ${e.message}`;
    }
    $('m-apply').onclick = async () => {
      const btn = $('m-apply');
      btn.disabled = true; btn.textContent = 'Applying…';
      $('form-error').textContent = '';
      try {
        const input = $('u-pass');
        const password = d.ssh_password ? '' : (input ? input.value : '');
        const res = await api(`/api/devices/${d.id}/display`, {
          method: 'POST',
          body: JSON.stringify({ dim_after: dimInput.value, off_after: offInput.value, password }),
        });
        d.dim_after = res.display.dim_after;
        d.off_after = res.display.off_after;
        closeModal();
        renderAll();
        toast(`Screen timers updated: dim ${fmtSeconds(d.dim_after)}, sleep ${fmtSeconds(d.off_after)}`);
      } catch (e) {
        $('form-error').textContent = e.message;
        btn.disabled = false; btn.textContent = 'Apply timers';
      }
    };
  }

  function rebootDevice() {
    const d = selectedDevice(); if (!d) return;
    openModal({
      title: 'Reboot device',
      sub: `Restart ${d.name} (${d.host}). The panel will be unavailable while it boots.`,
      body: `
        <div class="status-meta" style="margin-top:0">
          <div><strong>Target:</strong> ${esc(d.ssh_user)}@${esc(d.host)}:${esc(d.ssh_port)}</div>
          <div><strong>Command:</strong> systemctl reboot</div>
        </div>
        ${d.ssh_password ? '' : `<div class="field" style="margin-top:16px"><label>SSH/sudo password (optional)</label><input id="u-pass" type="password" placeholder="Leave blank to use SSH keys"></div>`}
        <div class="help">${d.ssh_password ? 'The saved SSH password is used automatically.' : 'Blank uses SSH keys / passwordless sudo.'}</div>
        <div class="form-error" id="form-error"></div>`,
      foot: `<button class="btn btn-ghost" id="m-cancel">Cancel</button><button class="btn btn-danger" id="m-reboot">Reboot</button>`,
      narrow: true,
    });
    $('m-cancel').onclick = closeModal;
    $('m-reboot').onclick = async () => {
      const btn = $('m-reboot');
      btn.disabled = true; btn.textContent = 'Rebooting…';
      $('form-error').textContent = '';
      try {
        const input = $('u-pass');
        const password = d.ssh_password ? '' : (input ? input.value : '');
        await api(`/api/devices/${d.id}/reboot`, { method: 'POST', body: JSON.stringify({ password }) });
        closeModal();
        toast(`${d.name} is rebooting`);
        state.health[d.id] = { online: false, error: 'Rebooting', checked_at: new Date().toISOString(), latency_ms: null, status_code: null };
        renderAll();
        setTimeout(() => { checkHealth(d.id).catch(() => {}); }, 10000);
        setTimeout(() => { checkHealth(d.id).catch(() => {}); }, 30000);
      } catch (e) {
        $('form-error').textContent = e.message;
        btn.disabled = false; btn.textContent = 'Reboot';
      }
    };
  }

  function openWebPage() {
    const d = selectedDevice(); if (!d) return;
    const url = `http://${d.host}:${d.web_port}/index.html?device=${encodeURIComponent(d.device_name)}`;
    window.open(url, '_blank', 'noopener');
  }

  function renderAll() {
    renderStats();
    renderDeviceList();
    renderDetail();
    renderVersions();
  }

  function bind() {
    $('btn-add').onclick = openAddModal;
    $('btn-add-empty').onclick = openAddModal;
    $('btn-refresh-all').onclick = checkAllHealth;
    $('btn-open').onclick = openWebPage;
    $('btn-check').onclick = () => { const d = selectedDevice(); if (d) checkHealth(d.id); };
    $('btn-screen').onclick = openDisplayModal;
    $('btn-reboot').onclick = rebootDevice;
    $('btn-edit').onclick = openEditModal;
    $('btn-delete').onclick = deleteDevice;
    $('btn-pull').onclick = pullFromDevice;
    $('btn-upload-config').onclick = openUploadConfigModal;
    $('btn-snapshot').onclick = openSnapshotModal;
    $('modal-close').onclick = closeModal;
    $('modal').addEventListener('click', (e) => { if (e.target === $('modal')) closeModal(); });
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeModal(); });
  }

  async function init() {
    bind();
    await loadDevices();
    renderAll();
    if (state.selectedId) {
      await loadVersions(state.selectedId);
      renderStats(); renderVersions();
    }
    checkAllHealth();
    setInterval(() => { checkAllHealth().catch(() => {}); }, 30000);
  }

  init().catch(e => {
    console.error(e);
    toast(e.message, 'err');
  });
})();
