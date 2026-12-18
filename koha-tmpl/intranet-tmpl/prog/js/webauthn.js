/* Passkeys and security keys. Options and responses have the format of Koha::Auth::WebAuthn. */
(() => {
    // Browsers can convert them on their own only since Chrome 129 and Safari 18.4
    const from_base64url = value =>
        Uint8Array.from(
            atob(value.replace(/-/g, "+").replace(/_/g, "/")),
            character => character.charCodeAt(0)
        );
    const to_base64url = buffer =>
        btoa(String.fromCharCode(...new Uint8Array(buffer)))
            .replace(/\+/g, "-")
            .replace(/\//g, "_")
            .replace(/=+$/, "");
    const from_descriptors = credentials =>
        credentials.map(credential => ({
            ...credential,
            id: from_base64url(credential.id),
        }));

    async function get_credential(options) {
        const { id, response } = await navigator.credentials.get({
            publicKey: {
                ...options,
                challenge: from_base64url(options.challenge),
                allowCredentials: from_descriptors(options.allowCredentials),
            },
        });
        return {
            id,
            response: {
                clientDataJSON: to_base64url(response.clientDataJSON),
                authenticatorData: to_base64url(response.authenticatorData),
                signature: to_base64url(response.signature),
                userHandle: response.userHandle
                    ? to_base64url(response.userHandle)
                    : undefined,
            },
        };
    }

    async function create_credential(options) {
        const { id, response } = await navigator.credentials.create({
            publicKey: {
                ...options,
                challenge: from_base64url(options.challenge),
                user: { ...options.user, id: from_base64url(options.user.id) },
                excludeCredentials: from_descriptors(
                    options.excludeCredentials
                ),
            },
        });
        return {
            id,
            response: {
                clientDataJSON: to_base64url(response.clientDataJSON),
                authenticatorData: to_base64url(
                    response.getAuthenticatorData()
                ),
                transports: response.getTransports(),
            },
        };
    }

    async function post(url, body = {}) {
        const response = await fetch(url, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify(body),
        });
        if (response.status === 204) return;
        if (response.status >= 500) throw new Error();

        if (response.ok) return response.json();

        const error = new Error();
        error.reason =
            response.status === 401
                ? "login_required"
                : (await response.json().catch(() => null))?.error_code ||
                  "refused";
        throw error;
    }

    function explain(error, base_url) {
        if (base_url && location.origin !== new URL(base_url).origin) {
            return __(
                "Passkeys and security keys can only be used at %s"
            ).format(base_url);
        }
        if (!window.PublicKeyCredential) {
            return __(
                "This browser does not support passkeys and security keys."
            );
        }
        if (error.name === "NotAllowedError") {
            return __("The request was cancelled or it has timed out.");
        }
        if (
            error.name === "InvalidStateError" ||
            error.reason === "already_added"
        ) {
            return __(
                "You have already added this device or security key. Choose another one."
            );
        }
        if (error.reason === "not_allowed") {
            return __(
                "Koha cannot add this key to your account. Choose a different key or contact your library."
            );
        }
        if (error.reason === "login_required") {
            return __("Please log in again.");
        }
        return __(
            "Koha could not complete the request. Please try again or contact your library."
        );
    }

    function on_click(button_id, action, fields = []) {
        const button = document.getElementById(button_id);
        if (!button) return;

        const controls = [button, ...fields].filter(Boolean);
        const error_message = document.getElementById("webauthn_error");
        button.addEventListener("click", async event => {
            event.preventDefault();
            if (button.form && !button.form.reportValidity()) return;

            error_message.hidden = true;
            controls.forEach(control => (control.disabled = true));
            try {
                await action(button);
            } catch (error) {
                const login_again = document.getElementById(
                    "webauthn_login_again"
                );
                if (error.reason === "login_required" && login_again) {
                    login_again.hidden = false;
                    login_again.querySelector("a").focus();
                    return;
                }
                controls.forEach(control => (control.disabled = false));
                error_message.textContent = explain(
                    error,
                    button.dataset.baseUrl
                );
                error_message.hidden = false;
                button.focus();
            }
        });
    }

    // Sends the login form with the response of a passkey or security key
    async function log_in(button, options, field_id) {
        const response = await get_credential(options);
        document.getElementById(field_id).value = JSON.stringify(response);
        button.form.requestSubmit();
    }

    document.addEventListener("DOMContentLoaded", () => {
        on_click("use_webauthn", button =>
            log_in(
                button,
                JSON.parse(button.dataset.options),
                "webauthn_response"
            )
        );

        on_click("log_in_with_passkey", async button =>
            log_in(
                button,
                await post("/api/v1/auth/webauthn/authentication"),
                "login_passkey"
            )
        );

        const name = document.getElementById("webauthn_nickname");
        const without_password = document.getElementById(
            "webauthn_passwordless"
        );
        async function add_key(button) {
            const url = "/api/v1/auth/webauthn/registration";
            const passwordless = without_password?.checked;
            const nickname = name.value.trim();
            const credential = await create_credential(
                await post(url, { passwordless })
            );
            try {
                await post(`${url}/verification`, {
                    credential,
                    passwordless,
                    nickname,
                });
            } catch (error) {
                if (error.reason) throw error;

                // Koha may have saved the key before the response was lost.
                const check_key = document.getElementById("webauthn_check_key");
                check_key.hidden = false;
                check_key.querySelector("a").focus();
                return;
            }
            if (button.dataset.message) alert(button.dataset.message);
            location.assign(button.dataset.nextPage);
        }
        on_click("add_webauthn", add_key, [name, without_password]);
    });
})();
