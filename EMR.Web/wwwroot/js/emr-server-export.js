/* Excel / CSV of a list built on the server (Services/ListExport.cs), for a page whose filters live in the browser.
 * The page's ExportLink action turns the filters into an encrypted download address (CLAUDE.md: no plain query
 * string in a page URL); the browser then opens it.
 *
 *   EmrServerExport.bind({ link: '/Controller/ExportLink', params: () => ({ branchId: ..., status: ... }) });
 *
 * Buttons: any element with data-server-export="excel" | "csv" (the page shows them by permission).
 */
window.EmrServerExport = (function () {
    function bind(cfg) {
        document.querySelectorAll('[data-server-export]').forEach(btn => btn.addEventListener('click', async () => {
            if (btn.disabled) return;
            btn.disabled = true;
            try {
                const q = new URLSearchParams();
                Object.entries((cfg.params && cfg.params()) || {}).forEach(([k, v]) => { if (v !== null && v !== undefined && v !== '') q.set(k, v); });
                q.set('format', btn.dataset.serverExport);
                const r = await fetch(cfg.link + '?' + q, { headers: { 'X-Requested-With': 'XMLHttpRequest', 'Accept': 'application/json' } });
                const b = r.ok ? await r.json() : null;
                const url = b && (b.url || (b.data && b.data.url));
                if (!url) throw new Error((b && (b.error || b.message)) || (r.status === 403 ? 'You do not have permission to export this list.' : 'The export could not be started.'));
                window.location.href = url;
            } catch (e) {
                if (window.Swal) Swal.fire({ icon: 'error', title: 'Export', text: e.message }); else alert(e.message);
            } finally { setTimeout(() => { btn.disabled = false; }, 1500); }
        }));
    }
    return { bind };
})();
