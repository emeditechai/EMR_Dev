/* A campaign's progress (Views/Campaign/Details.cshtml; SQLScripts/2299, 2665): counts in all and per channel, the
 * recipients (email or WhatsApp), cancel / retry failed, and the message as sent (email and WhatsApp, sample values).
 * URLs come from the server (data-* on #cdRoot). */
(function () {
    'use strict';
    const root = document.getElementById('cdRoot');
    if (!root) return;
    const D = root.dataset, id = Number(D.id);
    const H = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
    const NUM = new Intl.NumberFormat(window.emrCurrency?.culture || undefined);
    const n = v => NUM.format(v || 0);
    const token = () => $('input[name="__RequestVerificationToken"]').val();
    const LABEL = { S: 'Sent', F: 'Failed', P: 'Waiting', X: 'Skipped' };
    const STATUS = { DRAFT: 'Draft', SCHEDULED: 'Scheduled', SENDING: 'Sending...', COMPLETED: 'Completed', CANCELLED: 'Cancelled' };
    let st = '', ch = '', timer = null, lastStatus = '';
    const left = m => m < 2 ? 'a minute' : m < 90 ? `${n(Math.round(m))} minutes` : `${Math.floor(m / 60)} h ${Math.round(m % 60)} min`;

    function progress() {
        $.get(D.progress, { id }).done(p => {
            if (!p.success) return;
            $('#kTotal').text(n(p.total)); $('#kSent').text(n(p.sent)); $('#kPending').text(n(p.pending)); $('#kFailed').text(n(p.failed)); $('#kSkipped').text(n(p.skipped));
            const t = Math.max(p.total, 1);
            $('#bSent').css('width', 100 * p.sent / t + '%'); $('#bFailed').css('width', 100 * p.failed / t + '%'); $('#bSkipped').css('width', 100 * p.skipped / t + '%');
            $('#cEmail').text(`${n(p.emailSent)} / ${n(p.emailTotal)}`); $('#cEmailF').text(p.emailFailed ? ` · ${n(p.emailFailed)} failed` : '');
            $('#cWa').text(`${n(p.whatsAppSent)} / ${n(p.whatsAppTotal)}`); $('#cWaF').text(p.whatsAppFailed ? ` · ${n(p.whatsAppFailed)} failed` : '');
            $('#cdStatus').text(STATUS[p.status] || p.status);
            const pace = p.pace || {}, rate = (c, l) => pace[c] ? `${l} ${n(pace[c].perMinute)}/min, ${n(pace[c].gapSeconds)} s apart` : '';
            $('#cdPace').text(p.status === 'SENDING' || p.status === 'SCHEDULED'
                ? [p.emailPending ? rate('E', 'Email') : '', p.whatsAppPending ? rate('W', 'WhatsApp') : ''].filter(Boolean).join(' · ')
                  + (p.status === 'SENDING' && p.minutesLeft ? ` · about ${left(p.minutesLeft)} left` : '') : '');
            $('#cdTimes').text([p.startedAt ? 'Started ' + p.startedAt : null, p.completedAt ? (p.status === 'CANCELLED' ? 'Cancelled ' : 'Finished ') + p.completedAt : null].filter(Boolean).join(' · '));
            $('#cdCancel').toggle(p.status === 'SENDING' || p.status === 'SCHEDULED');
            $('#cdRetry').toggle(p.failed > 0 && (p.status === 'COMPLETED' || p.status === 'SENDING'));
            if (p.status !== lastStatus || p.status === 'SENDING') rows();
            lastStatus = p.status;
            clearTimeout(timer);
            if (p.status === 'SENDING' || p.status === 'SCHEDULED') timer = setTimeout(progress, 4000);
        });
    }
    function rows() {
        $.get(D.rows, { id, status: st, channel: ch, search: $('#cdSearch').val().trim() }).done(r => {
            if (!r.success) return;
            $('#cdRows').html(r.rows.length ? r.rows.map(x => `<tr><td class="ps-3">${H(x.name)}</td>
                <td class="text-nowrap"><i class="bi ${x.channel === 'W' ? 'bi-whatsapp cd-i-wa' : 'bi-envelope cd-i-mail'} me-1"></i>${H(x.to || '-')}</td>
                <td><span class="st st-${H(x.status)}">${LABEL[x.status] || H(x.status)}</span></td><td class="text-nowrap">${H(x.sentAt || '')}</td>
                <td class="small ${x.status === 'F' ? 'text-danger' : 'text-muted'}">${H(x.message || '')}</td></tr>`).join('')
                : '<tr><td colspan="5" class="text-center text-muted py-4">No recipients here.</td></tr>');
        });
    }
    $('.cd-filter').on('click', '.btn', function () { $('.cd-filter .btn').removeClass('active'); $(this).addClass('active'); st = this.dataset.st; rows(); });
    $('.cd-chfilter').on('click', '.btn', function () { $('.cd-chfilter .btn').removeClass('active'); $(this).addClass('active'); ch = this.dataset.ch; rows(); });
    let tSearch = null;
    $('#cdSearch').on('input', () => { clearTimeout(tSearch); tSearch = setTimeout(rows, 300); });

    $('#cdCancel').on('click', function () {
        const go = () => $.post(D.cancel, { __RequestVerificationToken: token(), id }).done(r => { if (!r.success && r.message && window.toastr) toastr.info(r.message); progress(); });
        if (window.Swal) Swal.fire({ title: 'Cancel this campaign?', text: 'Messages already sent cannot be recalled; the rest will not go out.', icon: 'warning', showCancelButton: true, confirmButtonText: 'Cancel campaign', confirmButtonColor: '#dc2626', cancelButtonText: 'Keep sending' })
            .then(r => { if (r.isConfirmed) go(); });
        else if (confirm('Cancel this campaign?')) go();
    });
    $('#cdRetry').on('click', function () {
        $.post(D.retry, { __RequestVerificationToken: token(), id }).done(r => { if (window.toastr) toastr[r.success ? 'success' : 'info'](r.message); progress(); });
    });

    // the message as composed (sample values), with the picture
    function waHtml(text) {
        const fmt = s => H(s)
            .replace(/(^|[\s(])\*(?!\s)([^*\n]+?)\*(?=$|[\s).,!?:;])/g, '$1<b>$2</b>')
            .replace(/(^|[\s(])_(?!\s)([^_\n]+?)_(?=$|[\s).,!?:;])/g, '$1<i>$2</i>')
            .replace(/(^|[\s(])~(?!\s)([^~\n]+?)~(?=$|[\s).,!?:;])/g, '$1<s>$2</s>')
            .replace(/(https?:\/\/[^\s<]+)/g, '<span class="wa-link">$1</span>');
        return String(text || '').split('\n').map(l => l.startsWith('> ') ? `<div class="wa-quote">${fmt(l.slice(2))}</div>` : fmt(l) + '<br>').join('').replace(/<br>$/, '');
    }
    async function picture() {
        if (!D.image) return '';
        try {
            const r = await fetch(D.image, { credentials: 'same-origin' });
            if (!r.ok) return '';
            const b = await r.blob();
            return await new Promise(ok => { const f = new FileReader(); f.onload = () => ok(f.result); f.onerror = () => ok(''); f.readAsDataURL(b); });
        } catch (e) { return ''; }
    }
    let msg = {};
    try { msg = JSON.parse(document.getElementById('cdMessage').textContent || '{}'); } catch (e) { msg = {}; }
    Promise.all([picture(), $.post(D.preview, {
        __RequestVerificationToken: token(), audienceType: D.audience, subject: msg.subject || '', designJson: msg.designJson || '',
        sendBranchId: D.branch, imagePlacement: D.image ? (D.placement || 'TOP') : ''
    })]).then(([pic, r]) => {
        $('#cdFrame').attr('srcdoc', pic ? r.html.split('cid:campaign-image').join(pic) : r.html);
        const text = r.whatsApp || '';
        $('#cdWaBubble').html((pic ? `<img class="wa-img" src="${pic}" alt="" />` : '') + `<div class="wa-text">${waHtml(text)}</div>`);
    });
    $('.cd-msgtab').on('click', '.btn', function () {
        $('.cd-msgtab .btn').removeClass('active'); $(this).addClass('active');
        $('#cdFrame').prop('hidden', this.dataset.pane !== 'email'); $('#cdWa').prop('hidden', this.dataset.pane !== 'wa');
    });

    progress(); rows();
})();
