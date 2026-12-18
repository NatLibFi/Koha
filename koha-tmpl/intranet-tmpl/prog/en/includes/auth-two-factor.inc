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
            <input id="register-2FA" class="btn [% IF TwoFA_setup && !webauthn_unavailable_reason %]btn-default[% ELSE %]btn-primary[% END %]" type="submit" value="Register with two-factor app" />
            [% IF email_registration_available %]
                <button id="use-email-2FA" class="btn btn-default" type="button">Use email instead of an app</button>
            [% END %]
            [% UNLESS TwoFA_setup %]
                <a class="cancel" href="/cgi-bin/koha/members/two_factor_auth.pl?borrowernumber=[% patron.borrowernumber | uri %]">Cancel</a>
            [% END %]
        </fieldset>
    </div>
[% END %]

[% BLOCK login_again %]
    <div class="alert alert-info">For security reasons, please <a href="/cgi-bin/koha/members/two_factor_auth.pl?logout.x=1">log in again</a> before you add another way to log in.</div>
[% END %]

[%# Adds a passkey or security key with js/webauthn.js, then goes to next_page. A message is shown before. Needs the policy of the patron. %]
[% BLOCK add_key_form %]
    [% SET security_key_only = !policy.is_met_by('passkey') %]
    [% IF TwoFA_setup %]
        [% IF security_key_only %]
            <h2>Add a security key</h2>
        [% ELSE %]
            <h2>Add a passkey or security key</h2>
        [% END %]
    [% END %]
    <div id="webauthn_error" class="alert alert-warning" role="alert" hidden></div>
    <div id="webauthn_login_again" role="alert" hidden>[% PROCESS login_again %]</div>
    <div id="webauthn_check_key" class="alert alert-warning" role="alert" hidden>
        [% IF TwoFA_setup %]
            Koha could not confirm whether your key was added. <a href="/cgi-bin/koha/mainpage.pl?logout.x=1">Return to the login screen</a> and try logging in with the key.
        [% ELSE %]
            Koha could not confirm whether your key was added. <a href="[% next_page | url %]">Check your list of keys</a> before trying again.
        [% END %]
    </div>
    [% IF security_key_only %]
        <p>Your library requires a hardware security key. Insert or connect your key to add it.</p>
    [% ELSIF !policy.is_met_by('otp') %]
        <p>Your library requires a passkey or security key. Use your phone, computer or security key to add one.</p>
    [% ELSE %]
        <p>Choose a passkey on your phone or computer, or connect a security key.</p>
    [% END %]
    [% IF TwoFA_setup %]
        <p>After adding your key, log in again.</p>
    [% END %]
    <form id="add-key-form">
        <p>
            <label for="webauthn_nickname">Name in Koha (optional):</label>
            <input type="text" id="webauthn_nickname" [% IF TwoFA_setup %]class="focus"[% END %] maxlength="255" aria-describedby="webauthn_name_hint" />
        </p>
        <p class="hint" id="webauthn_name_hint">Choose a name you will recognize, for example "Blue security key". Only Koha shows this name. You can change it later.</p>
        [% IF policy.is_passkey_login_available %]
            <p>
                <label for="webauthn_passwordless"><input type="checkbox" id="webauthn_passwordless" checked="checked" /> Log in without a password</label>
            </p>
            <p class="hint">To log in without a password, your key must support a PIN, fingerprint or face recognition. If it does not, or if others can unlock this device, clear the checkbox to use the key after your Koha password.</p>
        [% END %]
        <fieldset class="action">
            <button type="submit" id="add_webauthn" class="btn btn-primary" data-base-url="[% Koha.Preference('staffClientBaseURL') | html %]" data-next-page="[% next_page | html %]" data-message="[% message | html %]"
                ><i class="fa fa-key" aria-hidden="true"></i> [% IF security_key_only %]<span>Add a security key</span>[% ELSE %]<span>Add a passkey or security key</span>[% END %]</button
            >
        </fieldset>
    </form>
[% END %]
