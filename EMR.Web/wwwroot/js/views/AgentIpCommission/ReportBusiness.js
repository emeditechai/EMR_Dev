// Reports > LAB > Business for the franchise (Com Agent) commission (SQLScripts/2690).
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
        report: 'agentip-business', title: 'Franchise (Com Agent) Business', defaultRange: 'month', seeAll: true,
        dataUrl: cfg.dataUrl,
        branchName: cfg.branchName,
        searchPlaceholder: 'Bill No or patient...',
        filters: [DOCTOR, { id: 'commissionStatus', label: 'Commission', allLabel: 'Any status', options: [['COMPUTED', 'Computed'], ['PENDING', 'Pending'], ['PARTLY', 'Partly computed'], ['WAITING', 'Waiting for bill payment'], ['OMITTED', 'Omitted from IP'], ['NONE', 'No commission rate']] }],
        kpis: [
            { label: 'Com Agent business', color: '#1d4ed8', value: (s, h) => h.money(s.BilledAmount), sub: (s, h) => `${h.num(s.BillCount)} bill(s) &middot; ${h.num(s.PatientCount)} patient(s)` },
            { label: 'Franchises', color: '#475569', value: (s, h) => h.num(s.AgentCount), sub: (s, h) => `${h.num(s.ItemCount)} test(s) / package(s)` },
            { label: 'Commission computed', color: '#0f766e', value: (s, h) => h.money(s.CommissionComputed), sub: s => share(s.CommissionComputed, s.BilledAmount) + ' of billed' },
            { label: 'Commission pending', color: '#b45309', value: (s, h) => h.money(s.CommissionPending), sub: () => 'has a rate, not computed yet' },
            { label: 'Commission on', color: '#7c3aed', value: (s, h) => h.money(s.EligibleAmount), sub: (s, h) => `items with a rate, less discount ${h.money(s.DiscountAmount)}` }
        ],
        groups: [G_DOCTOR, { key: 'byStatus', label: 'Commission status', rowField: 'StatusLabel' }, G_MONTH, G_DATE],
        groupCols: [
            { field: 'BillCount', label: 'Bills', num: true }, { field: 'PatientCount', label: 'Patients', num: true },
            { field: 'BilledAmount', label: 'Billed', money: true }, { field: 'CommissionComputed', label: 'Computed', money: true },
            { field: 'CommissionPending', label: 'Pending', money: true }, { field: 'CommissionTotal', label: 'Total commission', money: true }
        ],
        shareOf: 'BilledAmount',
        cols: [
            C_DATE, C_BILL, C_PATIENT, C_DOCTOR,
            { label: 'Items', cls: 'text-end', html: (r, h) => h.num(r.ItemCount), text: r => r.ItemCount },
            C_BILLED,
            { label: 'Discount', cls: 'text-end amt', html: (r, h) => Number(r.DiscountAmount) > 0 ? `<span class="text-danger">${h.money(r.DiscountAmount)}</span>` : '<span class="text-muted">-</span>', text: r => r.DiscountAmount, sum: 'DiscountAmount' },
            { label: 'Commission on', cls: 'text-end amt', html: (r, h) => h.money(r.EligibleAmount), text: r => r.EligibleAmount, sum: 'EligibleAmount' },
            { label: 'Computed', cls: 'text-end amt', html: (r, h) => h.money(r.CommissionComputed), text: r => r.CommissionComputed, sum: 'CommissionComputed' },
            { label: 'Pending', cls: 'text-end amt', html: (r, h) => h.money(r.CommissionPending), text: r => r.CommissionPending, sum: 'CommissionPending' },
            { label: 'Status', html: (r, h) => h.pill(h.esc(r.StatusLabel), r.StatusCode === 'COMPUTED' ? 'bg-success-subtle text-success border-success-subtle' : r.StatusCode === 'NONE' || r.StatusCode === 'OMITTED' ? 'bg-secondary-subtle text-secondary border-secondary-subtle' : 'bg-warning-subtle text-warning-emphasis border-warning-subtle'), text: r => r.StatusLabel }
        ]
    });
})();
