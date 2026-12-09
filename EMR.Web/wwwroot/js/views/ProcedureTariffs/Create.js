// moved from Views/ProcedureTariffs/Create.cshtml (inline <script>) - EMR.Web string-literal limit (CS8103)
        function calculateTotal() {
            var total = 0;
            document.querySelectorAll('.fee-input').forEach(function (input) {
                var val = parseFloat(input.value) || 0;
                total += val;
            });
            document.getElementById('totalRateDisplay').innerText = '' + (window.emrCurrency?.symbol ?? '\u20B9') + '' + total.toLocaleString((window.emrCurrency?.culture ?? 'en-IN'), { minimumFractionDigits: (window.emrCurrency?.decimals ?? 2), maximumFractionDigits: (window.emrCurrency?.decimals ?? 2) });
        }

        document.querySelectorAll('.fee-input').forEach(function (input) {
            input.addEventListener('input', calculateTotal);
            input.addEventListener('change', calculateTotal);
        });

        calculateTotal();
    
