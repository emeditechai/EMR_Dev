/* Report section names (SQLScripts/2681) on the Descriptive Test Template list page. */
(function () {
    const box = document.getElementById('sectionNamesBox');
    if (!box) return;
    const rows = document.getElementById('sectionNamesRows');
    const msg = document.getElementById('sectionNamesMsg');
    const token = box.querySelector('input[name="__RequestVerificationToken"]').value;
    const canEdit = !!document.getElementById('sectionNamesAdd');
    const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
    const say = (text, ok) => { msg.className = 'small mt-2 ' + (ok ? 'text-success' : 'text-danger'); msg.textContent = text; };

    function row(s) {
        const dis = canEdit ? '' : ' disabled';
        return `<tr data-id="${s.sectionId}" data-name="${esc(s.sectionName)}">
            <td><input type="number" class="form-control form-control-sm" name="order" value="${s.sortOrder}" min="0" max="999"${dis}></td>
            <td><input class="form-control form-control-sm" name="name" value="${esc(s.sectionName)}" maxlength="200"${dis}></td>
            <td class="text-center"><input type="checkbox" class="form-check-input" name="mand"${s.isMandatory ? ' checked' : ''}${dis}></td>
            <td class="text-center"><input type="checkbox" class="form-check-input" name="active"${s.isActive ? ' checked' : ''}${dis}></td>
            <td class="text-center small text-muted">${s.sectionId ? s.usedIn + ' section' + (s.usedIn === 1 ? '' : 's') : 'new'}</td>
            <td>${canEdit ? '<button type="button" class="btn btn-sm btn-primary" data-save>Save</button>' : ''}</td></tr>`;
    }

    async function load() {
        const r = await fetch(box.dataset.get, { headers: { 'Accept': 'application/json' } });
        if (!r.ok) { rows.innerHTML = '<tr><td colspan="6" class="text-danger">Could not load the list.</td></tr>'; return; }
        const list = await r.json();
        rows.innerHTML = list.length ? list.map(row).join('') : '<tr><td colspan="6" class="text-muted">No section names yet.</td></tr>';
    }

    rows.addEventListener('click', async e => {
        const btn = e.target.closest('[data-save]');
        if (!btn) return;
        const tr = btn.closest('tr');
        const name = tr.querySelector('[name=name]').value.trim();
        const old = tr.dataset.name;
        const id = +tr.dataset.id;
        if (!name) { say('Enter the section name.'); return; }
        // a rename asks once, in the pop-up itself: the button becomes "Confirm rename"
        if (id && old && old !== name && btn.dataset.confirm !== name) {
            btn.dataset.confirm = name; btn.textContent = 'Confirm rename'; btn.classList.replace('btn-primary', 'btn-warning');
            say(`Rename "${old}" to "${name}"? Every template that has "${old}" will show "${name}". Press "Confirm rename" to go ahead.`);
            return;
        }
        btn.disabled = true;
        try {
            const r = await fetch(box.dataset.save, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', 'RequestVerificationToken': token },
                body: JSON.stringify({
                    sectionId: id, sectionName: name, sortOrder: +tr.querySelector('[name=order]').value || 100,
                    isMandatory: tr.querySelector('[name=mand]').checked, isActive: tr.querySelector('[name=active]').checked
                })
            });
            const d = r.ok ? await r.json() : { ok: false, message: 'Could not save (' + r.status + ').' };
            if (!d.ok) { say(d.message); return; }
            say(`Saved "${name}".` + (d.templatesRenamed ? ` Renamed in ${d.templatesRenamed} template section(s).` : ''), true);
            await load();
        } finally { btn.disabled = false; }
    });

    document.getElementById('sectionNamesAdd')?.addEventListener('click', () => {
        if (rows.querySelector('tr[data-id="0"]')) return;
        rows.insertAdjacentHTML('beforeend', row({ sectionId: 0, sectionName: '', sortOrder: 100, isMandatory: false, isActive: true, usedIn: 0 }));
        rows.querySelector('tr[data-id="0"] [name=name]').focus();
    });

    document.getElementById('sectionNamesModal').addEventListener('show.bs.modal', () => { msg.textContent = ''; load(); });
})();
