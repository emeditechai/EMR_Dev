// Lab Franchise Add / Edit - Bank Details (SQLScripts/2705).
// IFSC: capitals, letters/digits only (format checked by the form validation: 4 letters, 0, 6 letters/digits).
// Account number: digits only. If the form is submitted from the 2nd tab with a bank error, show the 1st tab.
(function () {
    document.querySelectorAll('.bank-ifsc').forEach(function (el) {
        el.addEventListener('input', function () {
            var v = el.value.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 11);
            if (v !== el.value) el.value = v;
        });
    });
    document.querySelectorAll('.bank-account').forEach(function (el) {
        el.addEventListener('input', function () {
            var v = el.value.replace(/[^0-9]/g, '').slice(0, 18);
            if (v !== el.value) el.value = v;
        });
    });

    var ifscRx = /^[A-Z]{4}0[A-Z0-9]{6}$/, accRx = /^[0-9]{9,18}$/;
    var form = document.querySelector('.bank-ifsc') && document.querySelector('.bank-ifsc').form;
    if (!form) return;
    form.addEventListener('submit', function (e) {
        var ifsc = form.querySelector('.bank-ifsc'), acc = form.querySelector('.bank-account');
        var i = (ifsc.value || '').trim(), a = (acc.value || '').trim();
        var msg = null, field = null;
        if (i && !ifscRx.test(i)) { msg = 'Enter a valid 11-character IFSC code: 4 letters, then 0, then 6 letters or digits (e.g. SBIN0001234).'; field = ifsc; }
        else if (a && !accRx.test(a)) { msg = 'Enter a valid account number: 9 to 18 digits, numbers only.'; field = acc; }
        else if (i && !a) { msg = 'Enter the account number for this IFSC code.'; field = acc; }
        else if (a && !i) { msg = 'Enter the IFSC code for this account number.'; field = ifsc; }
        if (!msg) return;
        e.preventDefault(); e.stopImmediatePropagation();
        var tab = document.querySelector('#tab-step1');
        if (tab && window.bootstrap) new bootstrap.Tab(tab).show();
        var span = field.parentElement.querySelector('[data-valmsg-for]');
        if (span) { span.textContent = msg; span.classList.add('field-validation-error'); }
        field.classList.add('is-invalid');
        setTimeout(function () { field.focus(); }, 200);
    }, true);
    form.querySelectorAll('.bank-ifsc, .bank-account').forEach(function (el) {
        el.addEventListener('input', function () { el.classList.remove('is-invalid'); });
    });
})();
