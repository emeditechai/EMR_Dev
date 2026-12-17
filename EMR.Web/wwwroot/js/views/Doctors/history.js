// Doctor Details > Audit History (SQLScripts/2679): loaded the first time the panel opens. Changes saved together are
// one entry (who, when) with each field's old -> new value; the chips filter by kind of change.
(function () {
    'use strict';
    var btn = document.getElementById('dhOpen'), panel = document.getElementById('dhPanel'), list = document.getElementById('dhList'),
        chips = document.getElementById('dhFilters');
    if (!btn || !panel || !list) return;

    var FIELDS = {
        MARKETING_EXEC: ['Marketing Executive', 'marketing', 'bi-person-badge'],
        EMAIL: ['Email ID', 'contact', 'bi-envelope'], PHONE: ['Phone Number', 'contact', 'bi-telephone'],
        PREFIX: ['Prefix', 'profile', 'bi-person'], NAME: ['Doctor Name', 'profile', 'bi-person'], GENDER: ['Gender', 'profile', 'bi-gender-ambiguous'],
        DOB: ['Date of Birth', 'profile', 'bi-calendar'], LICENSE: ['Medical License / MMC', 'profile', 'bi-card-text'],
        QUALIFICATION: ['Qualification', 'profile', 'bi-mortarboard'],
        PRIMARY_SPEC: ['Primary Speciality', 'profile', 'bi-heart-pulse'], SECONDARY_SPEC: ['Secondary Speciality', 'profile', 'bi-heart-pulse'],
        JOINING: ['Joining Date', 'profile', 'bi-calendar-check'], REFERRAL: ['Referral Doctor', 'profile', 'bi-share'],
        RMO: ['RMO', 'profile', 'bi-hospital'], PAYROLL: ['Under Payroll', 'profile', 'bi-wallet2'], SIGNATURE: ['Signature', 'profile', 'bi-pen'],
        DEPARTMENT: ['Department', 'mapping', 'bi-diagram-3'], BRANCH: ['Branch', 'mapping', 'bi-building'],
        ACTIVE: ['Status', 'status', 'bi-toggle-on'], SUSPENDED: ['Suspended', 'status', 'bi-pause-circle'],
        SUSPEND_REASON: ['Suspend Reason', 'status', 'bi-chat-left-text'], LOGIN: ['Login Account', 'status', 'bi-shield-lock']
    };
    var rows = null, filter = '';

    function esc(v) { return String(v == null ? '' : v).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }
    function when(v) {
        var d = new Date(v); if (isNaN(d)) return esc(v);
        return d.toLocaleDateString(undefined, { day: '2-digit', month: 'short', year: 'numeric' }) + ', ' + d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
    }
    function value(v) { return v == null || v === '' ? '<span class="dh-none">none</span>' : '<span class="dh-val">' + esc(v) + '</span>'; }
    function change(r) {
        var f = FIELDS[r.fieldCode] || [r.fieldCode, 'profile', 'bi-dot'];
        var body;
        if (r.fieldCode === 'DEPARTMENT' || r.fieldCode === 'BRANCH')
            body = r.newValue != null ? '<span class="dh-tag add"><i class="bi bi-plus-lg"></i>Added</span>' + value(r.newValue)
                                      : '<span class="dh-tag del"><i class="bi bi-dash-lg"></i>Removed</span>' + value(r.oldValue);
        else body = value(r.oldValue) + '<i class="bi bi-arrow-right dh-arrow"></i>' + value(r.newValue);
        return '<div class="dh-change" data-k="' + f[1] + '"><div class="dh-field"><i class="bi ' + f[2] + '"></i>' + esc(f[0]) + '</div><div class="dh-vals">' + body + '</div></div>';
    }
    function render() {
        if (!rows) return;
        var groups = [], byKey = {};
        rows.forEach(function (r) {
            var k = r.groupKey || ('x' + r.logId);
            if (!byKey[k]) { byKey[k] = { key: k, at: r.changedAt, by: r.changedByName, items: [] }; groups.push(byKey[k]); }
            byKey[k].items.push(r);
        });
        var html = '', shown = 0;
        groups.forEach(function (g) {
            if (g.key === 'created') {
                if (filter) return;
                html += '<div class="dh-entry created"><div class="dh-dot"><i class="bi bi-plus-circle-fill"></i></div><div class="dh-card">'
                    + '<div class="dh-head"><span class="dh-title">Doctor created</span><span class="dh-meta">' + when(g.at) + (g.by ? ' · ' + esc(g.by) : '') + '</span></div></div></div>';
                shown++; return;
            }
            var items = g.items.filter(function (r) { return !filter || (FIELDS[r.fieldCode] || [0, 'profile'])[1] === filter; });
            if (!items.length) return;
            shown++;
            html += '<div class="dh-entry"><div class="dh-dot"><i class="bi bi-pencil-fill"></i></div><div class="dh-card">'
                + '<div class="dh-head"><span class="dh-title">' + esc(g.by || 'System') + '</span><span class="dh-meta">' + when(g.at) + '</span></div>'
                + items.map(change).join('') + '</div></div>';
        });
        list.innerHTML = shown ? html : '<div class="dh-empty"><i class="bi bi-inbox"></i><div>' + (filter ? 'No changes of this kind yet.' : 'No changes recorded yet.') + '</div>'
            + '<small>Changes are recorded from now on (each save of the doctor, its marketing executive, departments and login).</small></div>';
    }
    function load() {
        list.innerHTML = '<div class="dh-empty"><span class="spinner-border spinner-border-sm me-2"></span>Loading...</div>';
        fetch(btn.dataset.url, { credentials: 'same-origin', headers: { 'Accept': 'application/json' } })
            .then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); })
            .then(function (j) {
                if (!j.success) throw new Error(j.message);
                rows = (j.rows || []).map(function (r) {   // camelCase whatever the API sent
                    var o = {}; Object.keys(r).forEach(function (k) { o[k.charAt(0).toLowerCase() + k.slice(1)] = r[k]; }); return o;
                });
                render();
            })
            .catch(function () {
                rows = null;
                list.innerHTML = '<div class="dh-empty text-danger"><i class="bi bi-exclamation-circle"></i><div>The history could not be loaded.</div>'
                    + '<button type="button" class="btn btn-sm btn-outline-primary mt-2" id="dhRetry">Try again</button></div>';
                document.getElementById('dhRetry').addEventListener('click', load);
            });
    }
    panel.addEventListener('show.bs.offcanvas', function () { if (!rows) load(); });
    chips && chips.addEventListener('click', function (e) {
        var c = e.target.closest('.dh-chip'); if (!c) return;
        chips.querySelectorAll('.dh-chip').forEach(function (x) { x.classList.toggle('active', x === c); });
        filter = c.dataset.f || ''; render();
    });
})();
