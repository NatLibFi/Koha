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

        const result = await response.json();
        if (response.ok) return result;

        const error = new Error(result.error);
        error.name =
            response.status === 401 ? "login_required" : result.error_code;
        throw error;
    }

    function explain(error, base_url) {
        if (location.origin !== new URL(base_url).origin) {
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
        if (["InvalidStateError", "already_added"].includes(error.name)) {
            return __(
                "You have already added this device or security key. Choose another one."
            );
        }
        if (error.name === "not_allowed") {
            return __("This is not a hardware security key.");
        }
        return __("Something went wrong: %s").format(error.message);
    }

    function on_click(button_id, action) {
        const button = document.getElementById(button_id);
        if (!button) return;

        const error_message = document.getElementById("webauthn_error");
        button.addEventListener("click", async () => {
            if (button.form && !button.form.reportValidity()) return;

            error_message.hidden = true;
            button.disabled = true;
            try {
                await action(button);
            } catch (error) {
                button.disabled = false;
                if (error.name === "login_required") {
                    document.getElementById("webauthn_login_again").hidden =
                        false;
                    return;
                }
                error_message.textContent = explain(
                    error,
                    button.dataset.baseUrl
                );
                error_message.hidden = false;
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

        on_click("add_webauthn", async button => {
            const url = "/api/v1/auth/webauthn/registration";
            const passwordless = document.getElementById(
                "webauthn_passwordless"
            )?.checked;
            const credential = await create_credential(
                await post(url, { passwordless })
            );
            await post(`${url}/verification`, {
                credential,
                passwordless,
                nickname: document.getElementById("webauthn_nickname").value,
            });
            if (button.dataset.message) alert(button.dataset.message);
            location.assign(button.dataset.nextPage);
        });
    });
})();
