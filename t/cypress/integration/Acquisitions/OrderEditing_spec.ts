describe("Order editing", () => {
    let data;

    beforeEach(() => {
        data = {};
        cy.login();
        cy.task("buildSampleObject", {
            object: "vendor",
            values: { active: 1 },
        })
            .then(vendor =>
                cy.task("insertObject", { type: "vendor", object: vendor })
            )
            .then(vendor => {
                data.vendor = vendor;
                return cy.task("insertSampleBiblio", { item_count: 0 });
            })
            .then(biblio => {
                data.biblio = biblio;
                return cy.task("query", {
                    sql: "INSERT INTO aqbudgetperiods (budget_period_startdate, budget_period_enddate, budget_period_description, budget_period_active) VALUES (CURRENT_DATE - INTERVAL 1 YEAR, CURRENT_DATE + INTERVAL 1 YEAR, 'Order regression test', 1)",
                });
            })
            .then(result => {
                data.period = result.insertId;
                return cy.task("query", {
                    sql: "INSERT INTO aqbudgets (budget_period_id, budget_code, budget_name, budget_amount) VALUES (?, 'ORDERTEST', 'Order regression test', 1000)",
                    values: [data.period],
                });
            })
            .then(result => {
                data.fund = result.insertId;
                return cy.task("insertObject", {
                    type: "basket",
                    object: {
                        name: "Order regression test",
                        vendor_id: data.vendor.id,
                        close_date: null,
                    },
                });
            })
            .then(basket => {
                data.basket = basket;
                return cy.task("query", {
                    sql: "UPDATE aqbasket SET create_items='receiving' WHERE basketno=?",
                    values: [basket.basket_id],
                });
            })
            .then(() =>
                cy.task("query", {
                    sql: "INSERT INTO aqorders (basketno, biblionumber, budget_id, quantity, quantityreceived, orderstatus, currency, listprice, ecost, rrp, tax_rate_on_ordering) SELECT ?, ?, ?, 1, 0, 'new', currency, 10, 10, 10, 0 FROM currency WHERE active=1 LIMIT 1",
                    values: [
                        data.basket.basket_id,
                        data.biblio.biblio.biblio_id,
                        data.fund,
                    ],
                })
            )
            .then(result => {
                data.order = result.insertId;
                expect(data.order).to.be.greaterThan(0);
                return cy.task("query", {
                    sql: "UPDATE aqorders SET parent_ordernumber=ordernumber WHERE ordernumber=?",
                    values: [data.order],
                });
            });
    });

    afterEach(() => {
        if (data.order)
            cy.task("query", {
                sql: "DELETE FROM aqorders WHERE ordernumber=?",
                values: [data.order],
            });
        if (data.invoice)
            cy.task("query", {
                sql: "DELETE FROM aqinvoices WHERE invoiceid=?",
                values: [data.invoice],
            });
        if (data.basket)
            cy.task("deleteSampleObjects", { basket: data.basket });
        if (data.fund)
            cy.task("query", {
                sql: "DELETE FROM aqbudgets WHERE budget_id=?",
                values: [data.fund],
            });
        if (data.period)
            cy.task("query", {
                sql: "DELETE FROM aqbudgetperiods WHERE budget_period_id=?",
                values: [data.period],
            });
        if (data.biblio) cy.task("deleteSampleObjects", data.biblio);
        if (data.vendor)
            cy.task("deleteSampleObjects", { vendor: data.vendor });
    });

    it("saves an existing order with absent, valid or invalid servicing JSON", () => {
        [null, "[]", "{"].forEach((instruction, index) => {
            const note = `Modified order ${index}`;
            cy.then(() =>
                cy.visit(
                    `/cgi-bin/koha/acqui/basket.pl?basketno=${data.basket.basket_id}`
                )
            );
            cy.contains("#orders a", "Modify").click();
            cy.get("#order_internalnote").clear().type(note);
            cy.intercept(
                { method: "POST", url: "**/acqui/addorder.pl", times: 1 },
                req => {
                    const body = new URLSearchParams(req.body);
                    if (instruction === null)
                        body.delete("servicing_instruction_groups_json");
                    else
                        body.set(
                            "servicing_instruction_groups_json",
                            instruction
                        );
                    req.body = body.toString();
                }
            ).as(`save${index}`);
            cy.get('#Aform input[type="submit"][value="Save"]').click();
            cy.wait(`@save${index}`)
                .its("response.statusCode")
                .should("eq", 302);
            cy.location("pathname").should(
                "eq",
                "/cgi-bin/koha/acqui/basket.pl"
            );
            cy.then(() =>
                cy.task("query", {
                    sql: "SELECT order_internalnote, servicing_instruction FROM aqorders WHERE ordernumber=?",
                    values: [data.order],
                })
            ).then(rows => {
                expect(rows).to.have.length(1);
                expect(rows[0].order_internalnote).to.eq(note);
                expect(rows[0].servicing_instruction).to.eq(
                    instruction === "[]" ? "[]" : null
                );
            });
        });
    });
});
