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

[% BLOCK login_again %]
    <div class="alert alert-info">For security reasons, please <a href="/cgi-bin/koha/members/two_factor_auth.pl?logout.x=1">log in again</a> before you add another way to log in.</div>
[% END %]

[%# Adds a passkey or security key with js/webauthn.js, then goes to next_page. A message is shown before. Needs the policy of the patron. %]
[% BLOCK add_key_form %]
    <div id="webauthn_error" class="alert alert-warning" role="alert" hidden></div>
    <div id="webauthn_login_again" role="alert" hidden>[% PROCESS login_again %]</div>
    [% IF !policy.is_met_by('passkey') %]
        <p>You need a hardware security key to log in. A passkey on a phone or computer is not enough.</p>
    [% ELSIF !policy.is_met_by('otp') %]
        <p>You need your phone, your computer or a security key to confirm your login. A code is not enough.</p>
    [% ELSE %]
        <p>Confirm your login with your phone, your computer or a security key.</p>
    [% END %]
    <p>
        <label for="webauthn_nickname">Name:</label>
        <input type="text" id="webauthn_nickname" maxlength="255" />
    </p>
    <p class="hint">To recognize it later, for example "Key at the circulation desk".</p>
    [% IF policy.is_passkey_login_available %]
        <p>
            <label for="webauthn_passwordless"><input type="checkbox" id="webauthn_passwordless" checked="checked" /> Log in without a password</label>
        </p>
        <p class="hint">A PIN, a fingerprint or your face replaces the password. This is quicker, and nobody can watch you type the password.</p>
        <p class="hint">Clear the check mark if other people can unlock the device, for example a shared computer. You will then always need your password too.</p>
    [% END %]
    <fieldset class="action">
        <button type="button" id="add_webauthn" class="btn btn-primary" data-base-url="[% Koha.Preference('staffClientBaseURL') | html %]" data-next-page="[% next_page | html %]" data-message="[% message | html %]"
            ><i class="fa fa-key" aria-hidden="true"></i> Add a passkey or security key</button
        >
    </fieldset>
[% END %]
