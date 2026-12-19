// Reports > LAB > Pending for the franchise (Com Agent) commission (SQLScripts/2690).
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
        report: 'agentip-pending', title: 'Franchise Commission Pending', defaultRange: 'month', seeAll: true,
        dataUrl: cfg.dataUrl,
        branchName: cfg.branchName,
        searchPlaceholder: 'Bill No, patient or test...',
        filters: [DOCTOR, { id: 'itemType', label: 'Type', allLabel: 'All types', options: TYPES },
                  { id: 'frequency', label: 'Disbursal', allLabel: 'Any frequency', options: [['Daily', 'Daily'], ['Weekly', 'Weekly'], ['Monthly', 'Monthly'], ['Quarterly', 'Quarterly'], ['Annually', 'Annually']] },
                  { id: 'billPayment', label: 'Bill payment', allLabel: 'Any', options: [['READY', 'Ready to calculate'], ['WAITING', 'Waiting for bill payment']] }],
        kpis: [
            { label: 'Commission pending', color: '#b45309', value: (s, h) => h.money(s.CommissionAmount), sub: (s, h) => `${h.num(s.AgentCount)} franchise(s)` },
            { label: 'Commission on', color: '#1d4ed8', value: (s, h) => h.money(s.BilledAmount), sub: (s, h) => `rate ${h.money(s.RateAmount)} less discount ${h.money(s.DiscountAmount)}` },
            { label: 'Bills', color: '#475569', value: (s, h) => h.num(s.BillCount), sub: (s, h) => `${h.num(s.ItemCount)} test(s) / package(s)` },
            { label: 'Oldest pending', color: '#b91c1c', value: (s, h) => h.num(s.OldestDays) + ' day(s)', sub: () => 'since the order date' },
            { label: 'Waiting for bill payment', color: '#0369a1', value: (s, h) => h.money(s.WaitingCommission), sub: (s, h) => `${h.num(s.WaitingBills)} bill(s) not fully paid` }
        ],
        groups: [G_DOCTOR, { key: 'byFrequency', label: 'Disbursal frequency', rowField: 'Frequency' }, { key: 'byItemType', label: 'Type', rowField: 'ItemType' }, { key: 'byPayment', label: 'Bill payment', rowField: 'PaymentLabel' }, G_DATE],
        groupCols: [
            { field: 'BillCount', label: 'Bills', num: true }, { field: 'ItemCount', label: 'Items', num: true },
            { field: 'BilledAmount', label: 'Commission on', money: true }, { field: 'CommissionAmount', label: 'Estimated commission', money: true },
            { field: 'OldestDays', label: 'Oldest (days)', num: true, total: 'max' }
        ],
        shareOf: 'CommissionAmount',
        cols: [
            C_DATE,
            { label: 'Days', cls: 'text-end', html: (r, h) => h.num(r.DaysPending), text: r => r.DaysPending },
            C_BILL, C_PATIENT, C_DOCTOR,
            { label: 'Disbursal', html: (r, h) => h.esc(r.Frequency || '-'), text: r => r.Frequency || '' },
            C_TYPE, C_ITEM, C_RATEAMT, C_DISC, C_BILLED, C_RATE,
            { label: 'Estimated commission', cls: 'text-end amt fw-bold', html: (r, h) => h.money(r.CommissionAmount), text: r => r.CommissionAmount, sum: 'CommissionAmount' },
            { label: 'Bill payment', html: (r, h) => r.PaymentCode === 'WAITING'
                ? h.pill('Waiting for payment', 'bg-info-subtle text-info-emphasis border-info-subtle') + `<div class="text-muted fs-9">due ${h.money(r.BillBalanceDue)}</div>`
                : h.pill('Ready', 'bg-success-subtle text-success border-success-subtle'), text: r => r.PaymentLabel }
        ]
    });
})();
