// The browser needs a virtual authenticator, only Chromium based browsers have it:
// https://chromedevtools.github.io/devtools-protocol/tot/WebAuthn/
describe("Passkeys and security keys", { browser: "!firefox" }, () => {
    const profile = "/cgi-bin/koha/members/two_factor_auth.pl";
    const preferences = {
        staffClientBaseURL: Cypress.config("baseUrl"),
        TwoFactorAuthentication: "enabled",
        TwoFactorAuthenticationAsSuperlibrarian: "inherit",
        TwoFactorAuthenticationPasswordless: "1",
        ForceLibrarySelection: "0",
        IndependentBranches: "0",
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

    const add_authenticator = () =>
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

    beforeEach(() => {
        reset_patron();
        cy.login();
        cy.title().should("eq", "Koha staff interface");

        cy.task("query", {
            sql: "SELECT variable, value FROM systempreferences WHERE variable IN (?, ?, ?, ?, ?, ?)",
            values: Object.keys(preferences),
        }).then(rows => {
            previous_preferences = Object.fromEntries(
                rows.map(({ variable, value }) => [variable, value ?? ""])
            );
        });
        set_preferences(preferences);

        webauthn("enable");
        add_authenticator();
    });

    afterEach(() => {
        webauthn("disable");
        reset_patron();
        log_out();
        cy.login();
        cy.title().should("eq", "Koha staff interface");
        cy.then(() => set_preferences(previous_preferences));
    });

    for (const passwordless of [false, true]) {
        const field = passwordless ? "#set-library-branch" : "#userid";
        it(`should focus ${field} when a library is required`, () => {
            set_preferences({
                TwoFactorAuthenticationPasswordless: passwordless ? "1" : "0",
                ForceLibrarySelection: "1",
            });
            log_out();
            cy.visit("/cgi-bin/koha/mainpage.pl");
            cy.get("#set-library-branch:required").should("have.value", "");
            cy.get("#log_in_with_passkey").should(
                passwordless ? "be.visible" : "not.exist"
            );
            cy.get(field).should("have.focus");
        });
    }

    it("should require a library before asking for a passkey", () => {
        add_key();
        cy.set_syspref("ForceLibrarySelection", "1");
        log_out();
        cy.visit("/cgi-bin/koha/mainpage.pl");
        cy.intercept("POST", "/api/v1/auth/webauthn/authentication").as(
            "loginOptions"
        );
        cy.get("#log_in_with_passkey").click();
        cy.get("#set-library-branch:invalid").should("have.focus");
        cy.get("@loginOptions.all").should("have.length", 0);
        cy.get("#set-library-branch")
            .select(1)
            .invoke("val")
            .then(library => {
                cy.get("#log_in_with_passkey").click();
                cy.wait("@loginOptions");
                cy.get("[data-logged-in-branch-code]").should(
                    "have.attr",
                    "data-logged-in-branch-code",
                    library
                );
            });
    });

    it("should be asked for after the password", () => {
        add_key();
        log_in_with_password_and_key();
        cy.reload();
        cy.title().should("eq", "Koha staff interface");
        cy.visit(profile);
        cy.get("#webauthn_credentials .login-key").should("be.visible");
    });

    it("should let the owner rename a key or use its default name", () => {
        add_key();
        const row = "#webauthn_credentials tbody tr";
        const name = row + " .key-name";
        const nickname = row + " input[name=nickname]";
        const edit = row + " .rename-key";
        const save = row + " .rename-key-form [type=submit]";
        const label = 'Sininen avain — Ä "desk" <b>key</b>';

        cy.get(row + " .login-key").should("not.exist");
        cy.get(name).then(key => {
            cy.wrap(key)
                .siblings(".rename-key")
                .should("have.attr", "aria-label", "Rename " + key.text());
        });
        cy.get(edit).click();
        cy.get(name).should("not.be.visible");
        cy.get(edit).should("not.be.visible");
        cy.get(nickname).should("have.focus").clear().type(label);
        cy.get(row + " [type=reset]").click();
        cy.get(edit).should("have.focus").click();
        cy.get(nickname).should("have.value", "Key at the desk");
        cy.get(nickname).clear().type("Temporary{esc}");
        cy.get(edit).should("have.focus").click();
        cy.get(nickname).should("have.value", "Key at the desk");
        cy.get(nickname).clear().type(label);
        cy.get(save).click();
        cy.get(name).should("contain.text", label);
        cy.get(name + " b").should("not.exist");

        cy.get(edit).click();
        cy.get(nickname).clear();
        cy.get(save).click();
        cy.get(name)
            .invoke("text")
            .should("match", /^Security key #\d+$/);
        cy.get(row).should("have.length", 1);
    });

    it("should identify the selected key when two names match", () => {
        add_key();
        log_in_with_password_and_key();
        cy.then(() =>
            webauthn("removeVirtualAuthenticator", { authenticatorId })
        );
        add_authenticator();
        add_key();

        const row = "#webauthn_credentials tbody tr";
        cy.get(row).should("have.length", 2);
        cy.get(row + " .key-name").then(names => {
            expect(names[0].textContent).not.to.equal(names[1].textContent);
        });
        cy.window().then(win => {
            cy.stub(win, "confirm").returns(false).as("confirmRemoval");
        });
        cy.get(row)
            .not(":has(.login-key)")
            .within(() => {
                cy.get(".key-name")
                    .invoke("text")
                    .then(name => {
                        cy.get("form[data-confirmation-msg] button").click();
                        cy.get("@confirmRemoval").should(
                            "have.been.calledOnceWith",
                            Cypress.sinon.match(name)
                        );
                    });
            });
        cy.get(row).should("have.length", 2);
        cy.get(row + " .login-key")
            .closest("tr")
            .find(".key-name")
            .invoke("text")
            .then(name => {
                cy.get("@confirmRemoval").then(confirm =>
                    confirm.returns(true)
                );
                cy.get(row)
                    .not(":has(.login-key)")
                    .find("form[data-confirmation-msg] button")
                    .click();
                cy.get("[role=status]").should(
                    "contain",
                    "The key has been removed"
                );
                cy.visit(profile);
                cy.get(row).should("have.length", 1).and("contain", name);
                cy.get(row + " .login-key").should("be.visible");
                cy.get(row + " .actions").should(
                    "contain",
                    "The last one cannot be removed"
                );
            });
    });

    it("should distinguish two unnamed keys added with Enter", () => {
        const add_unnamed_key = count => {
            cy.visit(profile);
            cy.get("#webauthn_nickname").type("{enter}");
            cy.get("#webauthn_credentials .key-name").should(
                "have.length",
                count
            );
        };
        add_unnamed_key(1);
        log_in_with_password_and_key();
        cy.then(() =>
            webauthn("removeVirtualAuthenticator", { authenticatorId })
        );
        add_authenticator();
        add_unnamed_key(2);

        cy.get("#webauthn_credentials .key-name").then(names => {
            expect(names[0].textContent).not.to.equal(names[1].textContent);
        });
        cy.get("#webauthn_credentials .login-key").should("have.length", 1);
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
        cy.reload();
        cy.title().should("eq", "Koha staff interface");
        cy.visit(profile);
        cy.get("#webauthn_credentials .login-key").should("be.visible");
    });

    it("should not replace the password if the user does not want it", () => {
        add_key({ passwordless: false });
        cy.get("#webauthn_credentials td").should(
            "contain",
            "Only after the password"
        );
        log_in_with_password_and_key();
    });

    it("should keep the chosen settings until registration finishes", () => {
        cy.visit(profile);
        let release;
        const pending = new Cypress.Promise(resolve => {
            release = resolve;
        });
        cy.intercept(
            "POST",
            "/api/v1/auth/webauthn/registration",
            () => pending
        );
        cy.get("#webauthn_nickname").type("  Desk  ");
        cy.get("#webauthn_passwordless").uncheck();
        cy.on("window:alert", cy.stub().as("notice"));
        cy.get("#add_webauthn").click();
        cy.get("#webauthn_nickname, #webauthn_passwordless").then(fields => {
            const locked = fields.filter(":disabled").length;
            release();
            expect(locked, "both settings are locked").to.equal(2);
        });
        cy.get("#webauthn_credentials tbody tr")
            .should("contain", "Desk (#")
            .and("contain", "Only after the password");
        cy.get("@notice").should("have.been.calledOnce");
    });

    it("should ask the user to log in again when setup expires", () => {
        cy.visit(profile);
        cy.intercept("POST", "/api/v1/auth/webauthn/registration", {
            statusCode: 401,
        });
        cy.get("#add_webauthn").click();
        cy.get("#webauthn_login_again a")
            .should("be.visible")
            .and("have.focus");
        cy.get("#webauthn_error").should("not.be.visible");
        cy.get("#add_webauthn").should("be.disabled");
    });

    it("should return focus to Add when registration cannot start", () => {
        cy.visit(profile);
        cy.intercept("POST", "/api/v1/auth/webauthn/registration", {
            statusCode: 503,
            body: "Service response",
        }).as("registration");
        cy.get("#add_webauthn").click();
        cy.wait("@registration");
        cy.get("#webauthn_nickname").should("be.enabled");
        cy.get("#webauthn_passwordless").should("be.enabled");
        cy.get("#webauthn_error")
            .should("be.visible")
            .and("not.contain.text", "Service response");
        cy.get("#add_webauthn").should("be.enabled").and("have.focus");
    });

    it("should offer a retry after a refusal without a JSON error", () => {
        cy.visit(profile);
        cy.intercept(
            "POST",
            "/api/v1/auth/webauthn/registration/verification",
            {
                statusCode: 403,
                body: "Service response",
            }
        ).as("verification");
        cy.get("#add_webauthn").click();
        cy.wait("@verification");
        cy.get("#webauthn_error")
            .should("be.visible")
            .and("not.contain.text", "Service response");
        cy.get("#webauthn_check_key").should("not.be.visible");
        cy.get("#add_webauthn").should("be.enabled").and("have.focus");
    });

    it("should offer to check the list if registration is not confirmed", () => {
        cy.visit(profile);
        cy.intercept(
            "POST",
            "/api/v1/auth/webauthn/registration/verification",
            {
                statusCode: 503,
            }
        ).as("verification");
        cy.get("#add_webauthn").click();
        cy.wait("@verification");
        cy.get("#webauthn_nickname").should("be.disabled");
        cy.get("#webauthn_passwordless").should("be.disabled");
        cy.get("#webauthn_check_key a")
            .should("be.visible")
            .and("have.focus")
            .and("have.attr", "href", profile);
        cy.get("#add_webauthn").should("be.disabled");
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
        cy.get("#log_in_with_passkey").should("have.focus");

        set_user_verified(true);
        cy.get("#log_in_with_passkey").click();
        cy.title().should("eq", "Koha staff interface");
    });
});
