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

    async function get_credential(options) {
        const { id, response } = await navigator.credentials.get({
            publicKey: {
                ...options,
                challenge: from_base64url(options.challenge),
                allowCredentials: options.allowCredentials.map(credential => ({
                    ...credential,
                    id: from_base64url(credential.id),
                })),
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
        return __("Something went wrong: %s").format(error.message);
    }

    document.addEventListener("DOMContentLoaded", () => {
        const button = document.getElementById("use_webauthn");
        if (!button) return;

        const error_message = document.getElementById("webauthn_error");
        button.addEventListener("click", async () => {
            error_message.hidden = true;
            button.disabled = true;
            try {
                const response = await get_credential(
                    JSON.parse(button.dataset.options)
                );
                document.getElementById("webauthn_response").value =
                    JSON.stringify(response);
                button.form.requestSubmit();
            } catch (error) {
                error_message.textContent = explain(
                    error,
                    button.dataset.baseUrl
                );
                error_message.hidden = false;
                button.disabled = false;
            }
        });
    });
})();
