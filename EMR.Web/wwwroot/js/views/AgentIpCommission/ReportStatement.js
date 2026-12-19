// Reports > LAB > Statement for the franchise (Com Agent) commission (SQLScripts/2690).
// Kept out of the view: EMR.Web is at the C# string-literal limit (CS8103). The view sets window.agentIpReport.
(function () {
    const cfg = window.agentIpReport || {};
    const pct = v => (Number(v) || 0).toFixed(2) + '%';
    const share = (a, b) => (Number(b) ? (Number(a) || 0) * 100 / Number(b) : 0).toFixed(2) + '%';
    const typePill = (t, h) => h.pill(h.esc(t || 'Test'), t === 'Package' ? 'bg-warning-subtle text-warning-emphasis border-warning-subtle'
        : t === 'Profile' ? 'bg-primary-subtle text-primary border-primary-subtle' : 'bg-secondary-subtle text-secondary border-secondary-subtle');
    const TYPES = [['Test', 'Test'], ['Profile', 'Profile'], ['Package', 'Package']];
    const DOCTOR = { id: 'agentId', label: 'Com Agent (franchise)', allLabel: 'All franchises', fromOptions: 'agentId' };
    const G_DOCTOR = { key: 'byAgent', label: 'Franchise', rowField: 'AgentId', byId: true };
    const G_DATE = { key: 'byDate', label: 'Date', rowField: 'OrderDay', name: (r, h) => h.fmtD(r.GroupName) };
    const G_MONTH = { key: 'byMonth', label: 'Month', rowField: 'OrderMonth' };
    const C_DATE = { label: 'Order date', cls: 'text-nowrap', html: (r, h) => h.fmtD(r.OrderDate), text: (r, h) => h.fmtD(r.OrderDate) };
    const C_BILL = { label: 'Bill No', html: (r, h) => `<span class="font-monospace fs-9">${h.esc(r.BillNo || '-')}</span>`, text: r => r.BillNo || '' };
    const C_PATIENT = { label: 'Patient', html: (r, h) => h.esc(r.PatientName || '-'), text: r => r.PatientName || '' };
    const C_DOCTOR = { label: 'Franchise', html: (r, h) => `<span class="fw-semibold">${h.esc(r.AgentName)}</span>`, text: r => r.AgentName };
    const C_RATEAMT = { label: 'Rate', cls: 'text-end amt', html: (r, h) => h.money(r.RateAmount), text: r => r.RateAmount, sum: 'RateAmount' };
    const C_DISC = { label: 'Discount', cls: 'text-end amt', html: (r, h) => Number(r.DiscountAmount) > 0 ? `<span class="text-danger">${h.money(r.DiscountAmount)}</span><div class="text-muted fs-9">${pct(r.DiscountPercent)}</div>` : '<span class="text-muted">-</span>', text: r => r.DiscountAmount, sum: 'DiscountAmount' };
    const C_TYPE = { label: 'Type', html: (r, h) => typePill(r.ItemType, h), text: r => r.ItemType };
    const C_ITEM = { label: 'Test / Profile / Package', html: (r, h) => h.esc(r.ItemLabel), text: r => r.ItemLabel };
    const C_BILLED = { label: 'Commission on', cls: 'text-end amt', html: (r, h) => h.money(r.BilledAmount), text: r => r.BilledAmount, sum: 'BilledAmount' };
    const C_RATE = { label: 'Rate %', cls: 'text-end', html: r => pct(r.CommissionRate), text: r => r.CommissionRate };

    LabReport.init({
        report: 'agentip-statement', title: 'Franchise Commission Statement', defaultRange: 'month', seeAll: true,
        dataUrl: cfg.dataUrl,
        branchName: cfg.branchName,
        searchPlaceholder: 'Bill No, patient or test...',
        filters: [DOCTOR, { id: 'itemType', label: 'Type', allLabel: 'All types', options: TYPES }, { id: 'paidStatus', label: 'Commission paid', allLabel: 'Paid & not paid', options: [['PAID', 'Paid'], ['UNPAID', 'Not paid']] }],
        kpis: [
            { label: 'Commission', color: '#0f766e', value: (s, h) => h.money(s.CommissionAmount), sub: (s, h) => `${h.num(s.AgentCount)} franchise(s)` },
            { label: 'Commission on', color: '#1d4ed8', value: (s, h) => h.money(s.BilledAmount), sub: (s, h) => `rate ${h.money(s.RateAmount)} less discount ${h.money(s.DiscountAmount)}` },
            { label: 'Effective rate', color: '#b45309', value: s => pct(s.EffectiveRate), sub: () => 'commission / billed' },
            { label: 'Bills', color: '#475569', value: (s, h) => h.num(s.BillCount), sub: (s, h) => `${h.num(s.ItemCount)} test(s) / package(s)` },
            { label: 'Commission paid', color: '#15803d', value: (s, h) => h.money(s.PaidAmount), sub: (s, h) => `${h.money(s.UnpaidAmount)} not paid` }
        ],
        groupCols: [
            { field: 'BillCount', label: 'Bills', num: true }, { field: 'ItemCount', label: 'Items', num: true },
            { field: 'RateAmount', label: 'Rate', money: true }, { field: 'DiscountAmount', label: 'Discount', money: true }, { field: 'BilledAmount', label: 'Commission on', money: true }, { field: 'CommissionAmount', label: 'Commission', money: true },
            { field: 'EffectiveRate', label: 'Rate %', num: true, total: 'none', fmt: v => pct(v) }
        ],
        shareOf: 'CommissionAmount',
        groups: [G_DOCTOR, G_MONTH, G_DATE, { key: 'byItemType', label: 'Type', rowField: 'ItemType' }, { key: 'byPaid', label: 'Commission paid', rowField: 'PaidLabel' }],
        cols: [
            C_DATE, C_BILL, C_PATIENT, C_DOCTOR, C_TYPE, C_ITEM, C_RATEAMT, C_DISC, C_BILLED, C_RATE,
            { label: 'Commission', cls: 'text-end amt fw-bold', html: (r, h) => h.money(r.CommissionAmount), text: r => r.CommissionAmount, sum: 'CommissionAmount' },
            { label: 'Computed', cls: 'text-nowrap', html: (r, h) => `${h.fmtD(r.ComputedDate)}<div class="text-muted fs-9">Ref #${h.esc(r.RunNo)} &middot; ${h.esc(r.Source)}</div>`, text: (r, h) => h.fmtD(r.ComputedDate) + ' #' + r.RunNo + ' ' + r.Source },
            { label: 'Commission paid', html: (r, h) => r.PaidLabel === 'Paid'
                ? h.pill('Paid', 'bg-success-subtle text-success border-success-subtle') + `<div class="text-muted fs-9">${h.fmtD(r.PaidDate)}${r.PaidReference ? ' · ' + h.esc(r.PaidReference) : ''}</div>`
                : h.pill('Not paid', 'bg-warning-subtle text-warning-emphasis border-warning-subtle'),
              text: (r, h) => r.PaidLabel + (r.PaidDate ? ' ' + h.fmtD(r.PaidDate) : '') + (r.PaidReference ? ' ' + r.PaidReference : '') }
        ]
    });
})();
