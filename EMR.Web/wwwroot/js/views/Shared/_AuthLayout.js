// moved from Views/Shared/_AuthLayout.cshtml (inline <script>) - EMR.Web string-literal limit (CS8103)
            // background slideshow: cross-fade to the next image every 7 s, in a loop; paused while the tab is hidden
            (function () {
                const slides = document.querySelectorAll('.auth-slide');
                let i = 0, timer = null;
                const next = () => { slides[i].classList.remove('on'); i = (i + 1) % slides.length; slides[i].classList.add('on'); };
                const start = () => { if (!timer) timer = setInterval(next, 7000); };
                const stop = () => { clearInterval(timer); timer = null; };
                document.addEventListener('visibilitychange', () => document.hidden ? stop() : start());
                start();
            })();

            // long e-mail / user name on the sign-in pages: the text shrinks to fit the field (down to 11.5px), the
            // whole value shows as a tooltip, and the start of it stays in view when the field is left
            (function () {
                const MIN = 11.5;
                const canvas = document.createElement('canvas').getContext('2d');
                const fit = (input) => {
                    const cs = getComputedStyle(input);
                    input.style.fontSize = '';
                    const base = parseFloat(getComputedStyle(input).fontSize);
                    const room = input.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight) - 2;
                    canvas.font = `${cs.fontWeight} ${base}px ${cs.fontFamily}`;
                    const width = canvas.measureText(input.value).width;
                    if (input.value && width > room) input.style.fontSize = Math.max(MIN, base * room / width) + 'px';
                    input.title = input.value;
                };
                document.querySelectorAll('.auth-login input.ar-input[type="email"], .auth-login input.ar-input[data-fit-text]').forEach(input => {
                    ['input', 'change'].forEach(e => input.addEventListener(e, () => fit(input)));
                    input.addEventListener('blur', () => { input.scrollLeft = 0; });
                    window.addEventListener('resize', () => fit(input));
                    fit(input);
                    setTimeout(() => fit(input), 300);   // after the browser fills a saved e-mail
                });
            })();
