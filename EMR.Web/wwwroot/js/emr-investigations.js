/* EMR Investigation Master list: status switch, Pull LAB Investigations (SQLScripts/2722) */
(function () {
    'use strict';
    const token = () => document.querySelector('#emrInvToken input[name="__RequestVerificationToken"]')?.value || '';

    document.querySelectorAll('.btn-toggle-active').forEach(btn => btn.addEventListener('click', async () => {
        btn.disabled = true;
        try {
            await fetch(`/EmrInvestigations/ToggleActive/${btn.dataset.id}`, { method: 'POST', body: new URLSearchParams({ __RequestVerificationToken: token() }) });
        } finally { location.reload(); }
    }));

    const form = document.getElementById('frmPullLab');
    form?.addEventListener('submit', async e => {
        e.preventDefault();
        const r = await Swal.fire({
            icon: 'question', title: 'Pull LAB investigations?',
            text: 'All active tests of the LAB Investigation Master are merged here by name. Same name: linked, your details stay. New name: added. The LAB master is not changed.',
            showCancelButton: true, confirmButtonText: 'Pull'
        });
        if (!r.isConfirmed) return;
        const b = form.querySelector('button');
        b.disabled = true;
        b.innerHTML = '<span class="spinner-border spinner-border-sm me-1"></span>Pulling...';
        form.submit();
    });
})();
