// Hospital Settings > Edit: NABL logos (SQLScripts/2684). Up to two; the chosen file is shown at its real size with
// its pixel size before saving. The file is uploaded exactly as chosen (no resize in the browser or on the server).
// Remove: a file just chosen is cleared (back to the saved logo, if any); a saved logo is removed on Save (Undo until then).
(function () {
    'use strict';
    var MAX = 2 * 1024 * 1024, OK = /^image\/(png|jpeg)$/i, EXT = /\.(png|jpe?g)$/i;
    function sizeText(img, bytes) {
        if (!img.naturalWidth) return '';
        var t = 'Actual size ' + img.naturalWidth + ' x ' + img.naturalHeight + ' px';
        return bytes ? t + ' - ' + (bytes < 1024 * 1024 ? Math.max(1, Math.round(bytes / 1024)) + ' KB' : (bytes / 1048576).toFixed(2) + ' MB') : t;
    }
    document.querySelectorAll('.nabl-slot').forEach(function (slot) {
        var file = slot.querySelector('.nabl-file'), img = slot.querySelector('.nabl-img'), box = slot.querySelector('.nabl-preview'),
            size = slot.querySelector('.nabl-size'), empty = slot.querySelector('.nabl-empty'), remove = slot.querySelector('.nabl-remove'),
            removed = slot.querySelector('.nabl-removed'), msg = slot.querySelector('.field-validation-error, .field-validation-valid'),
            saved = img.getAttribute('src') || '', url = null, bytes = 0;
        function say(text) {
            if (!msg) { msg = document.createElement('span'); msg.className = 'text-danger small d-block'; file.closest('.d-flex').after(msg); }
            msg.textContent = text || '';
            file.classList.toggle('is-invalid', !!text);
        }
        // state: 'new' (file chosen), 'saved' (saved logo kept), 'removed' (saved logo to remove), 'none'
        function show(state) {
            box.classList.toggle('d-none', state !== 'new' && state !== 'saved');
            removed.classList.toggle('d-none', state !== 'removed');
            empty.classList.toggle('d-none', state !== 'none');
            remove.value = state === 'removed' ? 'true' : 'false';
        }
        function clearChoice() {
            if (url) { URL.revokeObjectURL(url); url = null; }
            file.value = ''; bytes = 0;
        }
        img.addEventListener('load', function () { size.textContent = sizeText(img, bytes); });
        if (img.complete && saved) size.textContent = sizeText(img, 0);
        file.addEventListener('change', function () {
            var f = file.files && file.files[0];
            if (url) { URL.revokeObjectURL(url); url = null; }
            say('');
            if (!f) { bytes = 0; if (saved) { img.src = saved; show('saved'); } else show('none'); return; }
            if (!(OK.test(f.type) || EXT.test(f.name))) { say('NABL logo: png, jpg or jpeg only.'); file.value = ''; file.focus(); return; }
            if (f.size > MAX) { say('NABL logo must be up to 2 MB.'); file.value = ''; file.focus(); return; }
            bytes = f.size; url = URL.createObjectURL(f); img.src = url;
            show('new');
        });
        slot.querySelector('.nabl-remove-btn').addEventListener('click', function () {
            say('');
            var wasNew = !!(file.files && file.files.length);
            clearChoice();
            if (wasNew && saved) { img.src = saved; show('saved'); }      // undo the new choice: the saved logo stays
            else if (saved) show('removed');                               // the saved logo goes on Save
            else { img.removeAttribute('src'); size.textContent = ''; show('none'); }
        });
        slot.querySelector('.nabl-undo').addEventListener('click', function () { img.src = saved; show('saved'); });
    });
})();
