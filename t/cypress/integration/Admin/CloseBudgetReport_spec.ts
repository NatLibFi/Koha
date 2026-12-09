describe("Close budget report", () => {
    const budgetsPage = "/cgi-bin/koha/admin/aqbudgetperiods.pl";
    const destinationFundName = "Rollover destination fund";
    const fundHeading = "#closed_report tbody td.group";
    let sourceBudget: number;
    let destinationBudget: number;
    let sourceFund: number;
    let destinationFund: number;
    let vendor: number;
    let basket: number;

    const insert = (sql: string) =>
        cy.task<{ insertId: number }>("query", sql).its("insertId");

    const addBudget = (name: string, active: number) =>
        insert(`INSERT INTO aqbudgetperiods
            (budget_period_description, budget_period_startdate,
             budget_period_enddate, budget_period_active, budget_period_total)
            VALUES ('${name}', '2025-01-01', '2025-12-31', ${active}, 100)`);

    const addFund = (budget: number, name: string) =>
        insert(`INSERT INTO aqbudgets
            (budget_period_id, budget_code, budget_name, budget_amount)
            VALUES (${budget}, 'ROLLOVER', '${name}', 100)`);

    beforeEach(() => {
        sourceBudget = destinationBudget = sourceFund = destinationFund = 0;
        vendor = basket = 0;
        const label = `Close budget test ${Date.now()}`;

        cy.login();
        addBudget(`${label} source`, 0)
            .then(id => {
                sourceBudget = id;
                return addFund(id, "Rollover source fund");
            })
            .then(id => {
                sourceFund = id;
            });
        addBudget(`${label} destination`, 1)
            .then(id => {
                destinationBudget = id;
                return addFund(id, destinationFundName);
            })
            .then(id => {
                destinationFund = id;
            });
        insert(
            `INSERT INTO aqbooksellers (name, active) VALUES ('${label}', 1)`
        )
            .then(id => {
                vendor = id;
                return insert(`INSERT INTO aqbasket
                    (booksellerid, basketname, creationdate, closedate)
                    VALUES (${id}, '${label}', CURDATE(), CURDATE())`);
            })
            .then(id => {
                basket = id;
            });
    });

    afterEach(() => {
        if (basket) {
            cy.task("query", `DELETE FROM aqorders WHERE basketno = ${basket}`);
            cy.task("query", `DELETE FROM aqbasket WHERE basketno = ${basket}`);
        }
        if (vendor) {
            cy.task("query", `DELETE FROM aqbooksellers WHERE id = ${vendor}`);
        }
        cy.task(
            "query",
            `DELETE FROM aqbudgets WHERE budget_id IN (${sourceFund}, ${destinationFund})`
        );
        cy.task(
            "query",
            `DELETE FROM aqbudgetperiods
             WHERE budget_period_id IN (${sourceBudget}, ${destinationBudget})`
        );
    });

    const addOrders = (count: number) => {
        const order = `(${basket}, ${sourceFund}, CURDATE(), 1, 'ordered', 17.50, 17.50)`;
        return cy
            .task(
                "query",
                `INSERT INTO aqorders
                 (basketno, budget_id, entrydate, quantity, orderstatus,
                  ecost_tax_included, ecost_tax_excluded)
                 VALUES ${Array.from({ length: count }, () => order).join(", ")}`
            )
            .then(() =>
                cy.task<{ id: number }[]>(
                    "query",
                    `SELECT ordernumber AS id FROM aqorders WHERE basketno = ${basket} ORDER BY ordernumber`
                )
            );
    };

    const openCloseBudget = () =>
        cy.visit(
            `${budgetsPage}?op=close_form&budget_period_id=${sourceBudget}`
        );

    const moveOrders = () => {
        openCloseBudget();
        cy.get("#to_budget_period_id").select(String(destinationBudget));
        cy.get("#move_form input[type=submit]").click();
    };

    const checkFundHeading = () =>
        cy
            .get(fundHeading)
            .should("have.length", 1)
            .and("be.visible")
            .and("contain.text", destinationFundName);

    it("groups one moved order under its destination fund", () => {
        addOrders(1).then(([{ id }]) => {
            moveOrders();
            cy.contains(
                "#closed_report tbody td",
                new RegExp(`^${id}$`)
            ).should("be.visible");
            cy.task(
                "query",
                `SELECT budget_id FROM aqorders WHERE ordernumber = ${id}`
            ).should("deep.equal", [{ budget_id: destinationFund }]);
            checkFundHeading();
        });
    });

    it("groups a single order on the last page of a multi-row report", () => {
        addOrders(11).then(() => {
            moveOrders();
            const search = () =>
                cy.get("#closed_report_wrapper .dt-search input");
            const orderRows = () =>
                cy
                    .get("#closed_report tbody tr")
                    .filter(":has(td:not(.group, .dt-empty))");

            orderRows().should("have.length", 11);
            checkFundHeading();

            search().type("no matching rollover order");
            cy.get("#closed_report tbody td.dt-empty").should("be.visible");
            cy.get(fundHeading).should("not.exist");

            search().clear();
            cy.get("#closed_report_wrapper .dt-length select")
                .first()
                .select("10");
            orderRows().should("have.length", 10);
            checkFundHeading();
            cy.get("#closed_report_wrapper .dt-paging button.next")
                .first()
                .click();
            orderRows().should("have.length", 1);
            checkFundHeading();
        });
    });

    it("does not offer a transfer when the source has no unreceived orders", () => {
        openCloseBudget();
        cy.get("main .alert-info").should("be.visible");
        cy.get("#move_form").should("not.exist");
        cy.get("#closed_report").should("not.exist");
    });
});
