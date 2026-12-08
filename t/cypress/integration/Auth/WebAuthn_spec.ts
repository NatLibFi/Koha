// The browser needs a virtual authenticator, only Chromium based browsers have it:
// https://chromedevtools.github.io/devtools-protocol/tot/WebAuthn/
describe("Passkeys and security keys", { browser: "!firefox" }, () => {
    const profile = "/cgi-bin/koha/members/two_factor_auth.pl";
    const preferences = {
        staffClientBaseURL: Cypress.config("baseUrl"),
        TwoFactorAuthentication: "enabled",
        TwoFactorAuthenticationAsSuperlibrarian: "inherit",
        TwoFactorAuthenticationPasswordless: "1",
    };
    let previous_preferences;
    let authenticatorId;

    const webauthn = (command, params = {}) =>
        cy.then(() =>
            Cypress.automation("remote:debugger:protocol", {
                command: `WebAuthn.${command}`,
                params,
            })
        );

    const set_user_verified = isUserVerified =>
        cy.then(() =>
            webauthn("setUserVerified", { authenticatorId, isUserVerified })
        );

    const set_preferences = values =>
        Object.entries(values).forEach(([name, value]) =>
            cy.set_syspref(name, value)
        );

    const reset_patron = () =>
        cy.env(["kohaUsername"]).then(({ kohaUsername }) => {
            cy.task("query", {
                sql: `DELETE webauthn_credentials FROM webauthn_credentials
                      JOIN borrowers USING (borrowernumber) WHERE userid = ?`,
                values: [kohaUsername],
            });
            cy.task("query", {
                sql: "UPDATE borrowers SET auth_method = 'password' WHERE userid = ?",
                values: [kohaUsername],
            });
        });

    const add_key = ({ passwordless = true } = {}) => {
        cy.visit(profile);
        cy.get("#webauthn_nickname").type("Key at the desk");
        if (!passwordless) cy.get("#webauthn_passwordless").uncheck();
        cy.get("#add_webauthn").click();
        cy.get("#webauthn_credentials td").should("contain", "Key at the desk");
    };

    // The login form would be sent with the previous session otherwise
    const log_out = () => cy.clearAllCookies();

    const log_in_with_password_and_key = () => {
        log_out();
        cy.login();
        cy.get("#use_webauthn").click();
        cy.title().should("eq", "Koha staff interface");
    };

    beforeEach(() => {
        reset_patron();
        cy.login();
        cy.title().should("eq", "Koha staff interface");

        cy.task("query", {
            sql: "SELECT variable, value FROM systempreferences WHERE variable IN (?, ?, ?, ?)",
            values: Object.keys(preferences),
        }).then(rows => {
            previous_preferences = Object.fromEntries(
                rows.map(({ variable, value }) => [variable, value ?? ""])
            );
        });
        set_preferences(preferences);

        webauthn("enable");
        webauthn("addVirtualAuthenticator", {
            options: {
                protocol: "ctap2",
                transport: "usb",
                hasResidentKey: true,
                hasUserVerification: true,
                isUserVerified: true,
            },
        }).then(result => {
            authenticatorId = result.authenticatorId;
        });
    });

    afterEach(() => {
        webauthn("disable");
        reset_patron();
        log_out();
        cy.login();
        cy.title().should("eq", "Koha staff interface");
        cy.then(() => set_preferences(previous_preferences));
    });

    it("should be asked for after the password", () => {
        add_key();
        log_in_with_password_and_key();
    });

    it("should be added only once", () => {
        add_key();
        log_in_with_password_and_key();

        cy.visit(profile);
        cy.get("#add_webauthn").click();
        cy.get("#webauthn_error").should(
            "have.text",
            "You have already added this device or security key. Choose another one."
        );
        cy.get("#webauthn_credentials tbody tr").should("have.length", 1);
    });

    it("should replace the password", () => {
        add_key();

        log_out();
        cy.visit("/cgi-bin/koha/mainpage.pl");
        cy.get("#log_in_with_passkey").click();
        cy.title().should("eq", "Koha staff interface");
    });

    it("should not replace the password if the user does not want it", () => {
        add_key({ passwordless: false });
        cy.get("#webauthn_credentials td").should(
            "contain",
            "Only after the password"
        );
        log_in_with_password_and_key();
    });

    it("should be possible to try again", () => {
        add_key();

        log_out();
        cy.visit("/cgi-bin/koha/mainpage.pl");
        set_user_verified(false);
        cy.get("#log_in_with_passkey").click();
        cy.get("#webauthn_error").should(
            "have.text",
            "The request was cancelled or it has timed out."
        );

        set_user_verified(true);
        cy.get("#log_in_with_passkey").click();
        cy.title().should("eq", "Koha staff interface");
    });
});
