/* Reports > LAB > BOM Item Stock Register (SQLScripts/2652): current stock of the items the test BOMs and sample kits use.
   One row per item; its lots (data.lines) open under the row. Config from the view: window.LabBomItemStockPage { dataUrl, branchName }. */
(function () {
    const cfg = window.LabBomItemStockPage || {};
    const tone = { OUT: 'bad', LOW: 'warn', NEAREXP: 'warn', EXPIRED: 'bad', HELD: 'info', OK: 'good' };
    const lotTone = { USABLE: 'good', NEAREXP: 'warn', EXPIRED: 'bad', HELD: 'info' };
    const lotsOf = (r, data) => (data.lines || []).filter(l => l.ItemId === r.ItemId);
    const q = (n, u, h) => n == null ? '—' : `${QcRep.qty(n)} ${h.esc(u || '')}`;
    const packs = (r, h) => r.PackSize > 1 && r.UsablePacks != null ? `<div class="text-muted fs-9">${QcRep.qty(Math.round(r.UsablePacks * 100) / 100)} ${h.esc(r.PackUnit || 'pack')}</div>` : '';
    const days = n => n == null ? '' : n + (n === 1 ? ' day' : ' days');

    LabReport.init({
        report: 'bom-item-stock', title: 'BOM Item Stock Register', noDates: true,
        dataUrl: cfg.dataUrl, seeAll: true, branchName: cfg.branchName || '',
        searchPlaceholder: 'Item name / code or test...',
        filters: [
            { id: 'stockStatus', label: 'Stock', allLabel: 'Any stock status', options: [['OUT', 'Out of stock'], ['LOW', 'At / below reorder level'], ['NEAREXP', 'Near expiry'], ['EXPIRED', 'Expired stock to remove'], ['HELD', 'Stock on hold'], ['OK', 'In stock']] },
            { id: 'usage', label: 'Items', allLabel: 'Used in BOMs or kits', options: [['BOM', 'Used in test BOMs'], ['KIT', 'Used in sample kits'], ['ALL', 'Every active item']] },
            { id: 'categoryId', label: 'Category', allLabel: 'All categories', fromOptions: 'categoryId' },
            { id: 'storeId', label: 'Store', allLabel: 'All stores', fromOptions: 'storeId' }
        ],
        kpis: [
            { label: 'Items in stock', color: '#0f766e', value: (s, h) => h.num(s.InStock), sub: (s, h) => `of ${h.num(s.Items)} items · ${h.num(s.Stores)} store${s.Stores === 1 ? '' : 's'}` },
            { label: 'Out of stock', color: '#b91c1c', value: (s, h) => h.num(s.OutItems), sub: (s, h) => `${h.num(s.OutBomItems)} used in test BOMs · ${h.num(s.LowItems)} more at reorder level` },
            { label: 'Under a week of cover', color: '#b45309', value: (s, h) => h.num(s.UnderWeekCover), sub: () => 'at the last 30 days of use' },
            { label: 'Near expiry', color: '#c2410c', value: (s, h) => h.money(s.NearExpValue), sub: (s, h) => `${h.num(s.NearExpItems)} items within ${h.num(s.NearExpiryDays)} days` },
            { label: 'Expired / on hold', color: '#7c3aed', value: (s, h) => h.money(s.ExpiredValue), sub: (s, h) => `${h.num(s.ExpiredItems)} expired · ${h.num(s.HeldItems)} on hold` },
            { label: 'Stock value', color: '#1d4ed8', value: (s, h) => h.money(s.StockValue), sub: (s, h) => `${h.money(s.UsableValue)} usable` }
        ],
        groups: [
            { key: 'byStatus', label: 'Stock status', rowField: 'StatusLabel' },
            { key: 'byCategory', label: 'Category', rowField: 'CategoryId', byId: true },
            { key: 'byStore', label: 'Store', rowField: 'StoreId', byId: true, noDrill: true }
        ],
        groupCols: [
            { field: 'Items', label: 'Items', num: true },
            { field: 'NeedOrder', label: 'To order', num: true },
            { field: 'UsableValue', label: 'Usable value', money: true },
            { field: 'StockValue', label: 'Stock value', money: true }
        ],
        shareOf: 'StockValue',
        rowClass: r => r.StockStatus === 'OUT' ? 'row-muted' : '',
        cols: [
            { label: 'Item', html: (r, h) => QcRep.name(r.ItemName, r.ItemCode, h, `<div class="text-muted fs-9">${h.esc(r.CategoryName || '')}</div>`), text: r => `${r.ItemName} (${r.ItemCode})` },
            { label: 'Used in', html: (r, h) => (r.TestBoms ? `<div class="fw-semibold fs-9">${h.num(r.TestBoms)} test BOM${r.TestBoms === 1 ? '' : 's'}${r.Kits ? ` · ${h.num(r.Kits)} kit${r.Kits === 1 ? '' : 's'}` : ''}</div>` : r.Kits ? `<div class="fw-semibold fs-9">${h.num(r.Kits)} kit${r.Kits === 1 ? '' : 's'}</div>` : QcRep.pill('Not used', 'muted', h))
                  + (r.UsedInTests ? `<div class="text-muted fs-9">${h.esc(r.UsedInTests)}${r.TestBoms > 4 ? ', ...' : ''}</div>` : ''),
              text: r => r.UsedInTests || '' },
            { label: 'Usable', cls: 'text-end text-nowrap', html: (r, h) => `<span class="fw-semibold">${q(r.Usable, r.Unit, h)}</span>${packs(r, h)}`, text: r => r.Usable },
            { label: 'On hold / expired', cls: 'text-end text-nowrap', html: (r, h) => (r.HeldQty > 0 ? `<div>${q(r.HeldQty, r.Unit, h)} <span class="text-muted fs-9">hold</span></div>` : '') + (r.ExpiredQty > 0 ? `<div class="text-danger">${q(r.ExpiredQty, r.Unit, h)} <span class="fs-9">expired</span></div>` : '') || '<span class="text-muted">—</span>',
              text: r => `${r.HeldQty || 0} hold / ${r.ExpiredQty || 0} expired` },
            { label: 'Nearest expiry', cls: 'text-nowrap', html: (r, h) => r.NearestExpiry ? `${h.fmtD(r.NearestExpiry)}${r.NearExpQty > 0 ? `<div class="text-warning-emphasis fs-9">${q(r.NearExpQty, r.Unit, h)} near expiry</div>` : ''}` : '—', text: (r, h) => r.NearestExpiry ? String(r.NearestExpiry).slice(0, 10) : '' },
            { label: 'Reorder / on order', cls: 'text-end text-nowrap', html: (r, h) => `${r.ReorderLevel == null ? '—' : QcRep.qty(r.ReorderLevel) + ' ' + h.esc(r.PackUnit || '')}${r.OnOrder > 0 ? `<div class="text-primary fs-9">${q(r.OnOrder, r.Unit, h)} on order</div>` : ''}`, text: r => `${r.ReorderLevel ?? ''} / ${r.OnOrder || 0}` },
            { label: 'Use / day · cover', cls: 'text-end text-nowrap', html: (r, h) => r.PerDay > 0 ? `${q(Math.round(r.PerDay * 100) / 100, r.Unit, h)}<div class="fs-9 ${r.CoverDays != null && r.CoverDays < 7 ? 'text-danger fw-semibold' : 'text-muted'}">${days(r.CoverDays) || '—'} cover</div>` : '<span class="text-muted fs-9">no use in 30 days</span>',
              text: r => `${r.PerDay || 0} / ${r.CoverDays ?? ''}` },
            { label: 'Runs left', cls: 'text-end', html: (r, h) => r.RunsCovered == null ? '—' : h.num(r.RunsCovered), text: r => r.RunsCovered ?? '' },
            { label: 'Value', cls: 'text-end amt', html: (r, h) => `${QcRep.money(r.StockValue, h)}${r.UsableValue !== r.StockValue ? `<div class="text-muted fs-9">${h.money(r.UsableValue)} usable</div>` : ''}`, text: r => r.StockValue },
            { label: 'Status', html: (r, h) => QcRep.pill(r.StatusLabel, tone[r.StockStatus] || 'muted', h), text: r => r.StatusLabel }
        ],
        expand: {
            has: (r, data) => lotsOf(r, data).length > 0,
            html: (r, data, h) => QcRep.lines(lotsOf(r, data), [
                { label: 'Store', html: l => h.esc(l.StoreName) },
                { label: 'Lot', html: l => `<span class="font-monospace">${h.esc(l.LotNo || '—')}</span>` },
                { label: 'Expiry', html: l => l.ExpiryDate ? h.fmtD(l.ExpiryDate) + (l.DaysToExpiry != null ? ` <span class="text-muted">(${l.DaysToExpiry < 0 ? 'expired ' + -l.DaysToExpiry + ' d ago' : l.DaysToExpiry + ' d'})</span>` : '') : '—' },
                { label: 'State', html: l => QcRep.pill(l.LotStateLabel, lotTone[l.LotState] || 'muted', h) },
                { label: 'Qty', cls: 'text-end', html: l => q(l.Qty, r.Unit, h) },
                { label: 'Value', cls: 'text-end', html: l => h.money(l.Value) }
            ])
        },
        exportExtra: (rows, data) => ({
            sheet: 'Lots', title: 'Lots of the items',
            head: ['Item code', 'Item', 'Store', 'Lot', 'Expiry', 'State', 'Qty', 'Unit', 'Value'],
            rows: rows.flatMap(r => lotsOf(r, data).map(l => [r.ItemCode, r.ItemName, l.StoreName, l.LotNo || '', l.ExpiryDate ? String(l.ExpiryDate).slice(0, 10) : '', l.LotStateLabel, l.Qty, r.Unit, l.Value]))
        })
    });
})();
