// Reports > LAB > Unconfigured for the franchise (Com Agent) commission (SQLScripts/2691).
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
    const C_BILLED = { label: 'Billed', cls: 'text-end amt', html: (r, h) => h.money(r.BilledAmount), text: r => r.BilledAmount, sum: 'BilledAmount' };
    const C_RATE = { label: 'Rate %', cls: 'text-end', html: r => pct(r.CommissionRate), text: r => r.CommissionRate };

    LabReport.init({
        report: 'agentip-unconfigured', title: 'Com Agent Bills without Commission Rate', defaultRange: 'month', seeAll: true,
        dataUrl: cfg.dataUrl,
        branchName: cfg.branchName,
        searchPlaceholder: 'Bill No, patient or test...',
        filters: [DOCTOR, { id: 'reason', label: 'Reason', allLabel: 'Any reason', options: [['NO_SETUP', 'Franchise has no IP for Agent'], ['NO_PERIOD', 'No active IP for Agent on the order date'], ['NOT_LISTED', 'Item not in the IP for Agent']] }],
        kpis: [
            { label: 'Billed without a rate', color: '#b91c1c', value: (s, h) => h.money(s.BilledAmount), sub: (s, h) => `${h.num(s.BillCount)} bill(s) &middot; ${h.num(s.ItemCount)} item(s)` },
            { label: 'Franchise has no IP for Agent', color: '#475569', value: (s, h) => h.money(s.NoSetupAmount), sub: (s, h) => `${h.num(s.AgentCount)} franchise(s) in this report` },
            { label: 'No active period', color: '#b45309', value: (s, h) => h.money(s.NoPeriodAmount), sub: () => 'inactive, or order outside the effective dates' },
            { label: 'Item not listed', color: '#7c3aed', value: (s, h) => h.money(s.NotListedAmount), sub: () => 'test / package missing in the IP for Agent' }
        ],
        groups: [G_DOCTOR, { key: 'byReason', label: 'Reason', rowField: 'ReasonLabel' }, { key: 'byItem', label: 'Test / Profile / Package', rowField: 'ItemLabel' }, G_DATE],
        groupCols: [
            { field: 'BillCount', label: 'Bills', num: true }, { field: 'ItemCount', label: 'Items', num: true }, { field: 'BilledAmount', label: 'Billed', money: true }
        ],
        shareOf: 'BilledAmount',
        cols: [
            C_DATE, C_BILL, C_PATIENT, C_DOCTOR, C_TYPE, C_ITEM, C_BILLED,
            { label: 'Reason', html: (r, h) => h.pill(h.esc(r.ReasonLabel), r.ReasonCode === 'NO_SETUP' ? 'bg-secondary-subtle text-secondary border-secondary-subtle' : r.ReasonCode === 'NO_PERIOD' ? 'bg-warning-subtle text-warning-emphasis border-warning-subtle' : 'bg-danger-subtle text-danger border-danger-subtle'), text: r => r.ReasonLabel }
        ]
    });
})();
