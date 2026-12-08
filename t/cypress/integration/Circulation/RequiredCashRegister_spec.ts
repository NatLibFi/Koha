describe("Payment form cash register validation", () => {
    let objects, register_id, payment_type_id, saved_preferences;
    const preferences = [
        "UseCashRegisters",
        "RequireCashRegister",
        "RequirePaymentType",
    ];

    beforeEach(() => {
        objects = null;
        register_id = null;
        payment_type_id = null;
        saved_preferences = [];
        cy.login();
        cy.task("query", {
            sql: "SELECT variable, value FROM systempreferences WHERE variable IN (?, ?, ?)",
            values: preferences,
        }).then(rows => {
            saved_preferences = rows;
        });
        cy.set_syspref("RequirePaymentType", "1");
        cy.task("insertSamplePatron").then(result => {
            objects = result;
            cy.task("query", {
                sql: "INSERT INTO accountlines (borrowernumber, date, amount, amountoutstanding, debit_type_code, interface, description) VALUES (?, CURDATE(), 5, 5, 'OVERDUE', 'test', 'Cypress cash register charge')",
                values: [objects.patron.patron_id],
            });
        });
        cy.get("[data-logged-in-branch-code]")
            .first()
            .invoke("attr", "data-logged-in-branch-code")
            .then(branch => {
                expect(branch).not.to.be.empty;
                cy.task("query", {
                    sql: "INSERT INTO cash_registers (name, description, branch, branch_default, archived) VALUES (?, 'Cypress cash register', ?, 0, 0)",
                    values: [`CYREG${Date.now()}`, branch],
                }).then(result => {
                    register_id = result.insertId;
                    expect(register_id).to.be.greaterThan(0);
                });
            });
        cy.task("query", {
            sql: "INSERT INTO authorised_values (category, authorised_value, lib) VALUES ('PAYMENT_TYPE', ?, 'Cypress non-cash payment')",
            values: [`CYREG${Date.now()}`],
        }).then(result => {
            payment_type_id = result.insertId;
            expect(payment_type_id).to.be.greaterThan(0);
        });
    });

    afterEach(() => {
        if (objects) {
            cy.task("query", {
                sql: "DELETE FROM accountlines WHERE borrowernumber = ?",
                values: [objects.patron.patron_id],
            });
            cy.task("deleteSampleObjects", objects);
        }
        if (register_id) {
            cy.task("query", {
                sql: "DELETE FROM cash_registers WHERE id = ?",
                values: [register_id],
            });
        }
        if (payment_type_id) {
            cy.task("query", {
                sql: "DELETE FROM authorised_values WHERE id = ?",
                values: [payment_type_id],
            });
        }
        saved_preferences.forEach(({ variable, value }) => {
            cy.set_syspref(variable, value);
        });
    });

    const visitPayment = () => {
        cy.visit(
            `/cgi-bin/koha/members/paycollect.pl?borrowernumber=${objects.patron.patron_id}`
        );
        cy.get("#payfine").should($form => {
            expect($form.data("validator")).to.exist;
        });
        cy.get("#paid").clear().type("5.00");
        cy.get("#tendered").clear().type("5.00");
        cy.task("query", {
            sql: "SELECT authorised_value FROM authorised_values WHERE id = ?",
            values: [payment_type_id],
        }).then(rows => {
            cy.get("#payment_type").select(rows[0].authorised_value);
        });
    };

    const checkRegister = expected => {
        cy.get("#cash_register").then($register => {
            const validator = $register.closest("form").data("validator");
            expect(validator.element($register[0])).to.equal(expected);
        });
    };

    it("requires a register for non-cash payments when configured", () => {
        cy.set_syspref("UseCashRegisters", "1");
        cy.set_syspref("RequireCashRegister", "1");
        visitPayment();
        cy.get("#cash_register").invoke("val", "").trigger("change");
        checkRegister(false);
        cy.then(() => {
            cy.get("#cash_register").select(String(register_id));
        });
        checkRegister(true);
    });

    it("keeps the cash-only requirement when registers are optional", () => {
        cy.set_syspref("UseCashRegisters", "1");
        cy.set_syspref("RequireCashRegister", "0");
        visitPayment();
        cy.get("#cash_register").invoke("val", "").trigger("change");
        checkRegister(true);
        cy.get("#payment_type").select("CASH");
        checkRegister(false);
        cy.then(() => {
            cy.get("#cash_register").select(String(register_id));
        });
        checkRegister(true);
    });

    it("initializes payment validation when cash registers are disabled", () => {
        cy.set_syspref("UseCashRegisters", "0");
        cy.set_syspref("RequireCashRegister", "1");
        visitPayment();
        cy.get("#cash_register").should("not.exist");
        cy.get("#payfine").then($form => {
            expect($form.valid()).to.equal(true);
        });
    });
});
