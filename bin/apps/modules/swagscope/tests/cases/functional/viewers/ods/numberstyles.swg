#global private

using Core, Viewers

private struct Case
{
    label:    string
    expected: string
}

// Calc 24.2 displayed text (CSV export as shown) for number styles whose cached display strings are absent.
// Three rows follow Excel where Calc differs: -0.004 keeps its sign as 0.00 does in Excel, and the fractions omit Calc's space padding.
#test
{
    let workbook = expect Ods.load(scopeTestFixturePath("ods/number-styles.ods"))
    let sheet    = ref workbook.sheets[0]
    let cases: [..] const Case = [
        Case{"F1", "12.50"},
        Case{"F2", "1235"},
        Case{"F3", "1,234,567.89"},
        Case{"F4", "-9,876,543"},
        Case{"F5", "0003.142"},
        Case{"F6", "42"},
        Case{"F7", "7.3 kg"},
        Case{"F8", "Qty 15"},
        Case{"F9", "123.5 k"},
        Case{"F10", "-0.00"},
        Case{"F11", "-1,234.50"},
        Case{"P1", "13%"},
        Case{"P2", "12.35%"},
        Case{"P3", "-22.5%"},
        Case{"P4", "150%"},
        Case{"S1", "1.23E+04"},
        Case{"S2", "1.230E-004"},
        Case{"S3", "-9.9E+4"},
        Case{"R1", "3 3/4"},
        Case{"R2", "1/3"},
        Case{"R3", "2 1/2"},
        Case{"R4", "1 5/16"},
        Case{"R5", "-1 1/2"},
        Case{"C1", "$1,234.50"},
        Case{"C2", "1,234.50 €"},
        Case{"C3", "-£1,235"},
        Case{"C4", "CHF 100.00"},
        Case{"D1", "2026-05-18"},
        Case{"D2", "8/5/26"},
        Case{"D3", "Monday, May 18, 2026"},
        Case{"D4", "03 Dec 2026"},
        Case{"D5", "Fri 02.01"},
        Case{"D6", "2026-05-18 14:30:45"},
        Case{"D7", "February 1999"},
        Case{"D8", "18/5/2026 6:05 PM"},
        Case{"D9", "5/26"},
        Case{"T1", "14:30"},
        Case{"T2", "6:00 PM"},
        Case{"T3", "18:01:43"},
        Case{"T4", "01:02:03.46"},
        Case{"T5", "12:15 AM"},
        Case{"T6", "27:30:15"},
        Case{"T7", "100:05"},
        Case{"T8", "165 min"},
        Case{"T9", "00:00:00"},
        Case{"B1", "TRUE"},
        Case{"MC", "-2.5 neg"},
        Case{"MC", "2.5 pos"},
        Case{"MZ", "(1,234)"},
        Case{"MZ", "1,234"}
    ]
    var failures: String
    for item, index in cases
    {
        let label = unwrap sheet.cellAt({cast(u32, index), 0})
        let value = unwrap sheet.cellAt({cast(u32, index), 1})
        if label.text != item.label or value.text != item.expected
        {
            failures += Format.toString("% => [%] expected [%]\n", label.text, value.text, item.expected)
        }
    }

    Swag.require(failures.isEmpty())
}
