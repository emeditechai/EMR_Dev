/* Section Name dropdowns on Create Report Template / Edit (SQLScripts/2681):
   "+ Add new section name..." at the end of each list, and a pencil button to rename the chosen name.
   A rename is saved at once and changes the name in every template that uses it. */
(function () {
    const api = document.getElementById('sectionNameApi');
    if (!api) return;
    const tokenEl = document.querySelector('input[name="__RequestVerificationToken"]');
    const NEW = '__new__';
    const selects = () => [...document.querySelectorAll('select.section-name-select')];
    // the hidden copy that Add Section clones must learn new and renamed names too
    const allLists = () => selects().concat([...document.querySelectorAll('template')].flatMap(t => [...t.content.querySelectorAll('select.section-name-select')]));


    // one in-page dialog (Bootstrap modal) for asking a name, confirming and showing a message
    let dlg;
    function ask({ title, text = '', input = null, okText = 'OK', cancel = true }) {
        if (!dlg) {
            document.body.insertAdjacentHTML('beforeend', `
<div class="modal fade" id="snpModal" tabindex="-1" aria-hidden="true"><div class="modal-dialog modal-dialog-centered"><div class="modal-content">
  <div class="modal-header py-2"><h6 class="modal-title fw-bold" id="snpTitle"></h6><button type="button" class="btn-close" data-bs-dismiss="modal"></button></div>
  <div class="modal-body"><div id="snpText" class="small mb-2" style="white-space:pre-line"></div>
    <input id="snpInput" class="form-control form-control-sm" maxlength="200" />
    <div id="snpErr" class="text-danger small mt-1"></div></div>
  <div class="modal-footer py-2"><button type="button" class="btn btn-sm btn-outline-secondary" data-bs-dismiss="modal" id="snpCancel">Cancel</button>
    <button type="button" class="btn btn-sm btn-primary" id="snpOk"></button></div></div></div></div>`);
            dlg = { el: document.getElementById('snpModal') };
            dlg.bs = bootstrap.Modal.getOrCreateInstance(dlg.el);
        }
        const q = id => document.getElementById(id);
        q('snpTitle').textContent = title; q('snpText').textContent = text; q('snpErr').textContent = '';
        q('snpOk').textContent = okText; q('snpCancel').style.display = cancel ? '' : 'none';
        const inp = q('snpInput'); inp.style.display = input === null ? 'none' : ''; inp.value = input ?? '';
        return new Promise(resolve => {
            let result = null;
            const ok = () => {
                if (input !== null && !inp.value.trim()) { q('snpErr').textContent = 'Enter the section name.'; return; }
                result = input !== null ? inp.value.trim() : true; dlg.bs.hide();
            };
            q('snpOk').onclick = ok;
            inp.onkeydown = e => { if (e.key === 'Enter') { e.preventDefault(); ok(); } };
            dlg.el.addEventListener('hidden.bs.modal', () => resolve(result), { once: true });
            dlg.el.addEventListener('shown.bs.modal', () => { if (input !== null) { inp.focus(); inp.select(); } }, { once: true });
            dlg.bs.show();
        });
    }
    const tell = (text, title = 'Section name') => ask({ title, text, cancel: false });

    async function save(body) {
        const r = await fetch(api.dataset.save, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': tokenEl ? tokenEl.value : '' },
            body: JSON.stringify(body)
        });
        if (r.status === 403) return { ok: false, message: 'You do not have permission to change section names.' };
        if (!r.ok) return { ok: false, message: 'Could not save (' + r.status + ').' };
        return r.json();
    }
    async function list() {
        const r = await fetch(api.dataset.get, { headers: { 'Accept': 'application/json' } });
        return r.ok ? r.json() : [];
    }
    function titleOf(sel) {   // keep the card heading in step ("2. Findings")
        sel.dispatchEvent(new Event('change', { bubbles: true }));
    }

    // put "+ Add new" and the pencil on every Section Name dropdown (also ones added later by Add Section)
    function enhance(sel) {
        if (sel.dataset.snp) return;
        sel.dataset.snp = '1';
        const add = document.createElement('option');
        add.value = NEW; add.textContent = '+ Add new section name...';
        sel.appendChild(add);
        sel.dataset.prev = sel.value;
        const pen = document.createElement('button');
        pen.type = 'button';
        pen.className = 'btn btn-sm btn-outline-secondary ms-1 snp-rename';
        pen.title = 'Rename this section name (in every template)';
        pen.innerHTML = '<i class="bi bi-pencil"></i>';
        const wrap = document.createElement('div');
        wrap.className = 'd-flex align-items-center';
        sel.parentNode.insertBefore(wrap, sel);
        wrap.appendChild(sel); wrap.appendChild(pen);
    }
    function addOptionEverywhere(name, id) {
        allLists().forEach(s => {
            if ([...s.options].some(o => o.value === name)) return;
            const o = document.createElement('option');
            o.value = name; o.textContent = name; o.dataset.id = id;
            const before = s.querySelector(`option[value="${NEW}"]`);
            if (before) s.insertBefore(o, before); else s.appendChild(o);
        });
    }

    document.addEventListener('change', async e => {
        const sel = e.target;
        if (!sel.matches || !sel.matches('select.section-name-select')) return;
        if (sel.value !== NEW) { sel.dataset.prev = sel.value; return; }
        const name = (await ask({ title: 'Add new section name', text: 'For example "Obstetric Measurements". It is added to the list used by all templates.', input: '', okText: 'Add' })) || '';
        if (!name) { sel.value = sel.dataset.prev || ''; return; }
        const existing = [...sel.options].find(o => o.value.toLowerCase() === name.toLowerCase() && o.value !== NEW);
        if (existing) { sel.value = existing.value; sel.dataset.prev = sel.value; titleOf(sel); return; }
        const d = await save({ sectionId: 0, sectionName: name, sortOrder: 100, isMandatory: false, isActive: true });
        if (!d.ok) { await tell(d.message); sel.value = sel.dataset.prev || ''; return; }
        addOptionEverywhere(name, d.sectionId);
        sel.value = name; sel.dataset.prev = name; titleOf(sel);
    });

    document.addEventListener('click', async e => {
        const pen = e.target.closest && e.target.closest('.snp-rename');
        if (!pen) return;
        const sel = pen.parentNode.querySelector('select.section-name-select');
        const old = sel.value;
        if (!old || old === NEW) { await tell('Choose a section name first, then press the pencil to rename it.'); return; }
        const row = (await list()).find(x => x.sectionName === old);
        if (!row) { await tell(`"${old}" is not in the section name list. Pick another name for this section instead.`); return; }
        const name = (await ask({ title: 'Rename section name', okText: 'Rename', input: old,
            text: `"${old}" is used in ${row.usedIn} template section(s). The new name will show in all of them, and is saved straight away.` })) || '';
        if (!name || name === old) return;
        const d = await save({ sectionId: row.sectionId, sectionName: name, sortOrder: row.sortOrder, isMandatory: row.isMandatory, isActive: row.isActive });
        if (!d.ok) { await tell(d.message); return; }
        // the same name in every dropdown on this page
        allLists().forEach(s => [...s.options].forEach(o => {
            if (o.value === old) { o.value = name; o.textContent = name; if (s.value === name) { s.dataset.prev = name; titleOf(s); } }
        }));
    });

    selects().forEach(enhance);
    new MutationObserver(() => selects().forEach(enhance))
        .observe(document.getElementById('sectionsContainer') || document.body, { childList: true, subtree: true });
})();
