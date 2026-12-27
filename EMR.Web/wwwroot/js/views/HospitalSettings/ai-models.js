// Hospital Settings > OPD > "AI models on this server" (administrators): the common model folder shared by every EMR
// instance on the server, the AI server (EMR.AiServer: speech + language model), and the models - download, choose, test.
// DOCTOR_AI_VOICE_PLAN.md §1.
(function () {
    'use strict';
    const box = document.getElementById('aiModelsBox');
    if (!box) return;
    const body = box.querySelector('.ai-models-body');
    const url = k => box.dataset[k];
    const esc = v => String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
    const token = () => document.querySelector('input[name="__RequestVerificationToken"]')?.value || '';
    let poll = null, testResult = '';

    async function call(u, method) {
        try {
            const r = await fetch(u, { method: method || 'GET', headers: { 'RequestVerificationToken': token(), 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' } });
            return await r.json();
        } catch { return { success: false, message: 'EMR.Api could not be reached.' }; }
    }

    const size = mb => mb >= 1000 ? (mb / 1024).toFixed(1) + ' GB' : mb + ' MB';
    const check = (ok, yes, no) => `<span class="aim-check ${ok ? 'ok' : 'bad'}"><i class="bi ${ok ? 'bi-check-circle-fill' : 'bi-x-circle-fill'}"></i>${esc(ok ? yes : no)}</span>`;

    function render(d) {
        const m = d.machine || {}, sp = d.speechServer || {}, st = sp.state || {};
        const models = d.status?.models || [];
        const group = (kind, title, icon, note) => {
            const rows = models.filter(x => x.kind === kind);
            return `<div class="aim-group"><div class="aim-group-title"><i class="bi ${icon}"></i> ${title} <small>${note}</small></div>
                ${rows.map(x => `
                  <div class="aim-row ${x.active ? 'is-active' : ''}">
                    <div class="aim-name">${esc(x.label)} ${x.isDefault ? '<span class="aim-tag">recommended</span>' : ''}
                      <div class="aim-note">${esc(x.note)} · ${size(x.sizeMb)}</div>
                      ${x.error ? `<div class="aim-err">${esc(x.error)}</div>` : ''}</div>
                    <div class="aim-state">
                      ${x.downloading ? `<div class="aim-progress"><i style="width:${x.percent ?? 3}%"></i></div><span class="aim-pct">${x.percent ?? 0}%</span>`
                        : x.active ? '<span class="aim-badge active"><i class="bi bi-check2-circle"></i> In use</span>'
                        : x.present ? `<button type="button" class="btn btn-outline-primary btn-sm" data-activate="${esc(x.key)}">Use this</button>`
                        : `<button type="button" class="btn btn-outline-secondary btn-sm" data-download="${esc(x.key)}"><i class="bi bi-download me-1"></i>Download</button>`}
                    </div>
                  </div>`).join('')}</div>`;
        };
        body.innerHTML = `
          <div class="aim-summary">
            <div><span class="aim-k">Model folder</span><code>${esc(d.status?.root)}</code></div>
            <div><span class="aim-k">This server</span>${esc(m.os || '')} · ${m.cores || '?'} cores
              ${check(m.is64Bit, '64-bit', '32-bit app pool')} ${check(m.avx2 || m.arch === 'Arm64', 'AVX2', 'no AVX2 (slower)')}
              ${check(m.vcRuntime, 'Visual C++ runtime', 'Visual C++ runtime missing')}</div>
            <div><span class="aim-k">AI server</span>${sp.running
                ? `${check(true, 'running', '')} <span class="text-muted">speech: ${esc(st.activeModel || 'no model')} · ${st.loaded ? 'loaded' : 'loads on first use'} · ${st.served ?? 0} phrases served;
                   language model: ${esc(st.llmModel || 'not installed')}${st.llmModel ? ` · ${st.llmBusy ? 'answering' : st.llmLoaded ? 'loaded' : 'loads on first use'}` : ''}</span>`
                : `${check(false, '', 'not running')} <span class="text-muted">${esc(sp.error || '')}</span>`}</div>
            ${m.problem ? `<div class="aim-problem"><i class="bi bi-exclamation-triangle-fill"></i> ${esc(m.problem)}</div>` : ''}
            ${st.problem ? `<div class="aim-problem"><i class="bi bi-exclamation-triangle-fill"></i> AI server: ${esc(st.problem)}</div>` : ''}
            ${m.cores && m.cores <= 4 ? `<div class="aim-slow"><i class="bi bi-speedometer2"></i> This server has ${m.cores} cores: voice and suggestions will be slow (a suggestion can take a minute). 8 or more cores are recommended.</div>` : ''}
          </div>
          ${group('speech', 'Voice dictation', 'bi-mic', 'Whisper - English uses the model in use; Hindi / Bengali use large-v3 turbo when it is downloaded')}
          ${group('llm', 'Doctor AI assistant', 'bi-stars', 'language model in the AI server, shared by every instance')}
          <div class="aim-foot">
            <button type="button" class="btn btn-sm btn-outline-primary" id="aimTest"><i class="bi bi-lightning-charge me-1"></i>Test the AI model</button>
            <span class="aim-test">${testResult}</span>
            <span class="aim-help">No internet on the server? Copy the files into the folder above (whisper\\ and llm\\); they are picked up by themselves.</span>
          </div>`;
        body.querySelectorAll('[data-download]').forEach(b => b.addEventListener('click', async () => {
            b.disabled = true;
            const r = await call(`${url('downloadUrl')}?key=${encodeURIComponent(b.dataset.download)}`, 'POST');
            if (!r.success) alertLine(r.message);
            load();
        }));
        body.querySelectorAll('[data-activate]').forEach(b => b.addEventListener('click', async () => {
            b.disabled = true;
            const r = await call(`${url('activateUrl')}?key=${encodeURIComponent(b.dataset.activate)}`, 'POST');
            if (!r.success) alertLine(r.message);
            load();
        }));
        body.querySelector('#aimTest')?.addEventListener('click', async e => {
            const btn = e.currentTarget;
            btn.disabled = true;
            body.querySelector('.aim-test').innerHTML = '<span class="spinner-border spinner-border-sm me-1"></span>Loading the model and asking it…';
            const r = await call(url('testUrl'), 'POST');
            testResult = r.success
                ? `<span class="aim-check ok"><i class="bi bi-check-circle-fill"></i>Answered in ${(r.data.ms / 1000).toFixed(1)} s${r.data.loadMs ? ` (loading ${(r.data.loadMs / 1000).toFixed(1)} s)` : ''}: “${esc(r.data.text)}”</span>`
                : `<span class="aim-check bad"><i class="bi bi-x-circle-fill"></i>${esc(r.message)}</span>`;
            load();
        });
        clearTimeout(poll);
        if (models.some(x => x.downloading)) poll = setTimeout(load, 3000);
    }

    function alertLine(message) {
        testResult = `<span class="aim-check bad"><i class="bi bi-x-circle-fill"></i>${esc(message || 'That did not work.')}</span>`;
    }

    async function load() {
        const r = await call(url('statusUrl'));
        if (!r.success || !r.data) {
            body.innerHTML = `<div class="aim-problem"><i class="bi bi-exclamation-triangle-fill"></i> ${esc(r.message || 'The AI status could not be read.')}</div>`;
            return;
        }
        render(r.data);
    }

    // load when the OPD tab is shown (it is the first tab, so usually at once)
    load();
})();
