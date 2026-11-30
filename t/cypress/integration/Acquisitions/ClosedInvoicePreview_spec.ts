describe("Received order previews", () => {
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
        if (data.secondOrder)
            cy.task("query", {
                sql: "DELETE FROM aqorders WHERE ordernumber=?",
                values: [data.secondOrder],
            });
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

    it("opens received order previews in both open and closed invoices", () => {
        cy.then(() =>
            cy.task("query", {
                sql: "INSERT INTO aqinvoices (invoicenumber, booksellerid) VALUES ('Order regression test', ?)",
                values: [data.vendor.id],
            })
        ).then(result => {
            data.invoice = result.insertId;
            return cy.task("query", {
                sql: "UPDATE aqorders SET invoiceid=?, quantityreceived=1, orderstatus='complete', datereceived=CURRENT_DATE WHERE ordernumber=?",
                values: [data.invoice, data.order],
            });
        });
        [false, true].forEach(closed => {
            const errors = [];
            cy.then(() =>
                cy.task("query", {
                    sql: "UPDATE aqinvoices SET closedate=IF(?,CURRENT_DATE,NULL) WHERE invoiceid=?",
                    values: [closed, data.invoice],
                })
            );
            cy.then(() =>
                cy.visit(
                    `/cgi-bin/koha/acqui/parcel.pl?invoiceid=${data.invoice}`,
                    {
                        onBeforeLoad(win) {
                            win.addEventListener("error", event =>
                                errors.push(event.message)
                            );
                        },
                    }
                )
            );
            cy.get("#receivedt a.previewData").first().click();
            cy.location("pathname").should(
                "eq",
                "/cgi-bin/koha/acqui/parcel.pl"
            );
            cy.get("#dataPreview")
                .should("be.visible")
                .find("#main fieldset.rows")
                .should("be.visible");
            cy.then(() => expect(errors).to.deep.eq([]));
        });
    });

    it("keeps selecting pending orders for receiving on open invoices", () => {
        cy.then(() =>
            cy.task("query", {
                sql: "UPDATE aqorders SET orderstatus='ordered' WHERE ordernumber=?",
                values: [data.order],
            })
        )
            .then(() =>
                cy.task("query", {
                    sql: "INSERT INTO aqorders (basketno, biblionumber, budget_id, quantity, quantityreceived, orderstatus, currency, listprice, ecost, rrp, tax_rate_on_ordering) SELECT ?, ?, ?, 1, 0, 'ordered', currency, 10, 10, 10, 0 FROM currency WHERE active=1 LIMIT 1",
                    values: [
                        data.basket.basket_id,
                        data.biblio.biblio.biblio_id,
                        data.fund,
                    ],
                })
            )
            .then(result => {
                data.secondOrder = result.insertId;
                expect(data.secondOrder).to.be.greaterThan(0);
                return cy.task("query", {
                    sql: "UPDATE aqorders SET parent_ordernumber=ordernumber WHERE ordernumber=?",
                    values: [data.secondOrder],
                });
            })
            .then(() =>
                cy.task("query", {
                    sql: "INSERT INTO aqinvoices (invoicenumber, booksellerid) VALUES ('Pending order regression test', ?)",
                    values: [data.vendor.id],
                })
            )
            .then(result => {
                data.invoice = result.insertId;
                cy.intercept("GET", "**/api/v1/acquisitions/orders?*").as(
                    "pendingOrders"
                );
                cy.visit(
                    `/cgi-bin/koha/acqui/parcel.pl?invoiceid=${data.invoice}`
                );
            });

        cy.wait("@pendingOrders").its("response.statusCode").should("eq", 200);
        cy.get("#pending_orders input.selOrder")
            .should("have.length", 2)
            .check();
        cy.get("#select_multiple").should("contain", "(2)");
        cy.get("#pending_orders input.selOrder").first().uncheck();
        cy.get("#select_multiple").should("contain", "(1)");
        cy.get("#pending_orders input.selOrder").first().check();
        cy.intercept("GET", "**/acqui/orderreceive.pl?*").as("receiving");
        cy.get("#select_multiple").should("contain", "(2)").click();
        cy.wait("@receiving").its("response.statusCode").should("eq", 200);
        cy.location("pathname").should(
            "eq",
            "/cgi-bin/koha/acqui/orderreceive.pl"
        );
        cy.location("search").then(search => {
            const query = new URLSearchParams(search);
            expect(query.get("invoiceid")).to.eq(String(data.invoice));
            expect(query.get("multiple_orders").split(",").sort()).to.deep.eq(
                [String(data.order), String(data.secondOrder)].sort()
            );
        });
        cy.get("#multiple_orders").should("be.visible");
    });
});
