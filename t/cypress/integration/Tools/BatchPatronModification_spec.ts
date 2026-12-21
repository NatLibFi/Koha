describe("Batch patron modification - attribute clearing", () => {
    const tool = "/cgi-bin/koha/tools/modborrowers.pl";
    const original = {
        set: ["old single"],
        clear: ["old clear"],
        drop: ["old repeat one", "old repeat two"],
        keep: ["old keep", "old keep two"],
        untouched: ["untouched"],
    };
    let codes;
    let fixtures;

    beforeEach(() => {
        fixtures = [];
        const prefix = `batch${Date.now().toString(36)}`;
        codes = Object.fromEntries(
            Object.keys(original).map(key => [key, `${prefix}_${key}`])
        );
        cy.login();
        cy.task("insertSamplePatron", {})
            .then(sample => {
                fixtures.push(sample);
                return cy.task("insertSamplePatron", {
                    library: sample.library,
                    patron_category: sample.patron_category,
                });
            })
            .then(sample => {
                fixtures.push(sample);
            });
        cy.then(() => {
            const types = Object.entries(codes);
            cy.task("query", {
                sql: `INSERT INTO borrower_attribute_types (code, description, repeatable)
                      VALUES ${types.map(() => "(?, ?, ?)").join(", ")}`,
                values: types.flatMap(([key, code]) => [
                    code,
                    `Batch test ${key}`,
                    Number(key === "drop" || key === "keep"),
                ]),
            });
            const rows = fixtures.flatMap(({ patron }) =>
                Object.entries(original).flatMap(([key, values]) =>
                    values.map(value => [patron.patron_id, codes[key], value])
                )
            );
            cy.task("query", {
                sql: `INSERT INTO borrower_attributes (borrowernumber, code, attribute)
                      VALUES ${rows.map(() => "(?, ?, ?)").join(", ")}`,
                values: rows.flat(),
            });
        });
    });

    afterEach(() => {
        if (fixtures.length) {
            cy.task("deleteSampleObjects", fixtures);
        }
        cy.task("query", {
            sql: "DELETE FROM borrower_attribute_types WHERE code IN (?, ?, ?, ?, ?)",
            values: Object.values(codes),
        });
    });

    function expectAttributes(patronId, expected) {
        const entries = Object.entries(expected).flatMap(([key, values]) =>
            values.map(value => `${codes[key]}=${value}`)
        );
        cy.task("query", {
            sql: "SELECT code, attribute FROM borrower_attributes WHERE borrowernumber = ?",
            values: [patronId],
        }).then(rows => {
            expect(
                rows.map(({ code, attribute }) => `${code}=${attribute}`),
                `stored attributes for patron ${patronId}`
            ).to.have.members(entries);
        });
    }

    function modify(attributes, expected) {
        cy.then(() => {
            const [selected, control] = fixtures.map(
                ({ patron }) => patron.patron_id
            );
            cy.visit(tool);
            cy.contains("By borrowernumber").click();
            cy.get("#borrowernumberlist").type(String(selected));
            cy.get("#useborrowernumber_panel")
                .find('input[type="submit"]')
                .click();
            cy.get('input[name="city"]').clear().type("Batch test city");
            for (let index = 1; index < attributes.length; index++) {
                cy.get("li.attributes").last().find("a.add_attributes").click();
            }
            attributes.forEach(({ key, value, clear }, index) => {
                cy.get("li.attributes")
                    .eq(index)
                    .find('select[name="patron_attributes"]')
                    .select(codes[key]);
                if (clear) {
                    cy.get("li.attributes")
                        .eq(index)
                        .find('input[name="disable_input"]')
                        .check();
                } else {
                    cy.get("li.attributes")
                        .eq(index)
                        .find('input[name="patron_attributes_value"]')
                        .type(value);
                }
            });
            cy.get('input[name="mainformsubmit"]').click();
            cy.contains("New batch patron modification").should("be.visible");
            cy.task("query", {
                sql: "SELECT city FROM borrowers WHERE borrowernumber = ?",
                values: [selected],
            })
                .its("0.city")
                .should("eq", "Batch test city");
            expectAttributes(control, original);
            expectAttributes(selected, { ...original, ...expected });
        });
    }

    it("clears multiple selected attributes and keeps both new repeatable values", () => {
        modify(
            [
                { key: "set", value: "new single" },
                { key: "drop", clear: true },
                { key: "clear", clear: true },
                { key: "keep", value: "new repeat one" },
                { key: "keep", value: "new repeat two" },
            ],
            {
                set: ["new single"],
                drop: [],
                clear: [],
                keep: ["new repeat one", "new repeat two"],
            }
        );
    });

    it("clears one repeatable attribute and updates another attribute", () => {
        modify(
            [
                { key: "drop", clear: true },
                { key: "set", value: "new single" },
            ],
            { drop: [], set: ["new single"] }
        );
    });

    it("updates attributes when no clear checkbox is selected", () => {
        modify(
            [
                { key: "set", value: "new single" },
                { key: "keep", value: "new repeat one" },
                { key: "keep", value: "new repeat two" },
            ],
            { set: ["new single"], keep: ["new repeat one", "new repeat two"] }
        );
    });
});
