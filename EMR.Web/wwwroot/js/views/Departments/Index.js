// Master > Departments list: filter the rows by department, type and status (all rows are on the page).
(function () {
    const rows = [...document.querySelectorAll('#deptFilters ~ .dashboard-panel tr.dept-row')];
    if (!rows.length) return;
    const type = document.getElementById('fType'), status = document.getElementById('fStatus');
    const count = document.getElementById('fCount'), none = document.getElementById('deptNoMatch');

    const dept = new TomSelect('#fDept', {
        placeholder: 'Type to search a department...', allowEmptyOption: true, maxOptions: null,
        searchField: ['text'], onChange: apply
    });

    function apply() {
        const id = dept.getValue(), t = type.value, s = status.value;
        let n = 0;
        rows.forEach(r => {
            const show = (!id || r.dataset.id === id) && (!t || r.dataset.type === t) && (!s || r.dataset.active === s);
            r.hidden = !show;
            if (show) r.querySelector('.dept-no').textContent = ++n;
        });
        none.hidden = n > 0;
        count.textContent = (id || t || s) ? `${n} of ${rows.length} shown` : `${rows.length} shown`;
        type.classList.toggle('border-primary', !!t);
        status.classList.toggle('border-primary', !!s);
    }
    function clear() { dept.clear(true); type.value = ''; status.value = ''; apply(); }

    type.addEventListener('change', apply);
    status.addEventListener('change', apply);
    document.getElementById('fClear').addEventListener('click', clear);
    document.getElementById('fClear2')?.addEventListener('click', clear);
})();
