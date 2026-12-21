[% USE raw %]
<!-- slip-print.inc -->
<script nonce="[% Koha.CSPNonce | $raw %]" data-tt-allowed="true">
    [% IF ( Koha.Preference('IntranetSlipPrinterJS') ) %]
        let autoprint = false;
        [% Koha.Preference('IntranetSlipPrinterJS') | $raw %]
    [% ELSE %]
        let autoprint = true;
        // afterprint can fire before print() returns. Defer closing so the
        // browser can finish handling the print dialog first.
        window.addEventListener('afterprint', function () {
            window.setTimeout(function () {
                window.close();
            }, 100);
        }, { once: true });
        window.addEventListener('load', function() {
            window.print();
        });
    [% END %]
</script>
<!-- / slip-print.inc -->
