// Doctor Add / Edit (SQLScripts/2678): the doctor's login signs in with the e-mail, so "Is Login Required" is disabled
// while Email ID is empty (Email ID may be optional by Hospital Settings > LAB > Doctor Email & Phone Mandatory).
// An existing active login (Edit) is never switched off here: clearing its e-mail shows the e-mail message and Save
// stays blocked by the e-mail check, so the login is not lost by accident.
(function () {
    'use strict';
    var mail = document.getElementById('EmailId'), toggle = document.getElementById('isLoginRequired');
    if (!mail || !toggle) return;
    var hint = document.getElementById('loginNeedsEmail'), box = toggle.closest('.form-check');
    var hasLogin = toggle.dataset.hasLogin === '1';
    function sync() {
        var empty = !mail.value.trim();
        var off = empty && !(hasLogin && toggle.checked);
        if (off && toggle.checked) { toggle.checked = false; toggle.dispatchEvent(new Event('change', { bubbles: true })); }
        toggle.disabled = off;
        toggle.title = off ? "Enter the doctor's Email ID to enable a login." : '';
        if (box) box.classList.toggle('opacity-75', off);
        if (hint) hint.classList.toggle('d-none', !off);
    }
    mail.addEventListener('input', sync);
    mail.addEventListener('change', sync);
    sync();
})();
