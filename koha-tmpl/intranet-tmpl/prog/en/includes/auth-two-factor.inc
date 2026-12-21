[% BLOCK registration_form %]
    <div id="registration-form" style="display: none;">
        [% SET email_registration_available = Koha.Preference('TwoFactorAuthenticationEmailFallback') && ( notice_email_address || patron.notice_email_address ) %]
        <div id="email-registration-info" class="alert alert-info" style="display: none;">
            <p>A code has been sent to your email address. Enter it below to enable two-factor authentication.</p>
            <p>You will receive the code by email each time you log in.</p>
        </div>
        <div class="alert alert-info authenticator-only">
            <p>We recommend cloud-based mobile authenticator apps such as Authy, Duo Mobile, and LastPass. They can restore access if you lose your hardware device.</p>
            <p>Can't scan the code?</p>
            <p>To add the entry manually, provide the following details to the application on your phone.</p>
            <p>Account: "<span id="issuer">[% issuer | html %]</span>: <span id="key_id">[% key_id | html %]</span>"</p>
            <p>Key: "<span id="key_secret">[% secret32 | html %]</span>"</p>
            <p>Time based: Yes</p>
        </div>

        <div id="errors" class="alert alert-error" style="display: none;"></div>

        <fieldset class="rows">
            <input type="hidden" id="secret32" name="secret32" value="[% secret32 | html %]" />
            <ol>
                <li class="authenticator-only">
                    <label for="qr_code">QR code: </label>
                    <img id="qr_code" src="" />
                </li>
                <li>
                    <label for="pin_code">PIN code: </label>
                    <input type="text" id="pin_code" name="pin_code" value="" autocomplete="one-time-code" inputmode="numeric" autocapitalize="off" />
                </li>
            </ol>
        </fieldset>
        <fieldset class="action">
            <input id="register-2FA" class="btn btn-primary" type="submit" value="Register with two-factor app" />
            [% IF email_registration_available %]
                <button id="use-email-2FA" class="btn btn-default" type="button">Use email instead of an app</button>
            [% END %]
            <a class="cancel" href="/cgi-bin/koha/members/two_factor_auth.pl?borrowernumber=[% patron.borrowernumber | uri %]">Cancel</a>
        </fieldset>
    </div>
[% END %]
