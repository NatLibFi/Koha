type PrintFixture = {
    patron: { patron_id: number };
    items: [{ external_id: string }];
};

const staff = "/cgi-bin/koha";
const preferences = ["IntranetSlipPrinterJS", "SpineLabelAutoPrint"];

function visitPrintPage(path: string, dispatchBeforePrintReturns: boolean) {
    let dispatching = false;
    let closedDuringDispatch = false;

    cy.visit(path, {
        onBeforeLoad(win) {
            cy.stub(win, "close")
                .callsFake(() => {
                    closedDuringDispatch ||= dispatching;
                })
                .as("closeWindow");
            cy.stub(win, "print")
                .callsFake(() => {
                    const afterPrint = () => {
                        dispatching = true;
                        win.dispatchEvent(new win.Event("afterprint"));
                        dispatching = false;
                    };
                    if (dispatchBeforePrintReturns) {
                        afterPrint();
                    } else {
                        win.queueMicrotask(afterPrint);
                    }
                })
                .as("printWindow");
        },
    });

    return () =>
        expect(closedDuringDispatch, "close during afterprint").to.be.false;
}

describe("Automatic slip printing", () => {
    let fixture: PrintFixture;
    let originalPreferences: { name: string; value: string }[];

    beforeEach(() => {
        cy.login();
        cy.task<typeof originalPreferences>("query", {
            sql: "SELECT variable AS name, value FROM systempreferences WHERE variable IN (?, ?)",
            values: preferences,
        }).then(rows => {
            originalPreferences = rows;
        });
        cy.set_syspref("IntranetSlipPrinterJS", "");
        cy.set_syspref("SpineLabelAutoPrint", "1");
        cy.task<PrintFixture>("insertSampleCheckout").then(data => {
            fixture = data;
        });
    });

    afterEach(() => {
        cy.task("deleteSampleObjects", [fixture]);
        cy.visit(`${staff}/mainpage.pl`);
        originalPreferences.forEach(({ name, value }) => {
            cy.set_syspref(name, value);
        });
    });

    [true, false].forEach(dispatchBeforePrintReturns => {
        const timing = dispatchBeforePrintReturns ? "before" : "after";

        it(`closes the quick slip when afterprint fires ${timing} print returns`, () => {
            const path = `${staff}/members/printslip.pl`;
            const query = `borrowernumber=${fixture.patron.patron_id}&print=issueqslip`;
            const checkTiming = visitPrintPage(
                `${path}?${query}`,
                dispatchBeforePrintReturns
            );

            cy.get("@printWindow").should("have.been.calledOnce");
            cy.get("@closeWindow")
                .should("have.been.calledOnce")
                .then(checkTiming);
        });
    });

    it("closes an automatically printed spine label after the dialog", () => {
        const barcode = encodeURIComponent(fixture.items[0].external_id);
        cy.clock(0, ["setTimeout", "clearTimeout"]);
        visitPrintPage(
            `${staff}/labels/spinelabel-print.pl?barcode=${barcode}`,
            true
        );

        cy.get("@printWindow").should("have.been.calledOnce");
        cy.tick(99);
        cy.get("@closeWindow").should("not.have.been.called");
        cy.tick(1);
        cy.get("@closeWindow").should("have.been.calledOnce");
    });

    it("lets staff edit a spine label before manually printing it", () => {
        cy.set_syspref("SpineLabelAutoPrint", "0");
        const barcode = encodeURIComponent(fixture.items[0].external_id);
        visitPrintPage(
            `${staff}/labels/spinelabel-print.pl?barcode=${barcode}`,
            true
        );

        cy.get("@printWindow").should("not.have.been.called");
        cy.get("@closeWindow").should("not.have.been.called");
        cy.contains("button", "Edit this label").click();
        cy.get("#spinelabel").should("have.attr", "contenteditable", "true");
        cy.get("#spinelabel")
            .type(" Revised")
            .should("contain.text", "Revised");
        cy.contains("button", "Print this label").click();
        cy.get("@printWindow").should("have.been.calledOnce");
    });
});
