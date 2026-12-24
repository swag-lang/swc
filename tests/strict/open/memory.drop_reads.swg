#global #[Swag.StrictSafety]
#global private
using Core

// The end of a value is a call: what its 'opDrop' reads through a view must still be there.

struct Report
{
    #[Swag.View]
    text: string
}

impl Report
{
    mtd opDrop()
    {
        discard .text.count
    }
}

func ownerEndsFirst()
{
    var report = Report{""}
    let name   = String.from("a")
    report.text = name.toString()     // swc-expected-error {{strict_err_escaping_view}}
}

func ownerClearedFirst()
{
    var name   = String.from("a")
    let report = Report{name.toString()}
    name.clear()     // swc-expected-error {{strict_err_ended_view}}
    discard name.length
}

// Right: the report ends first.
func reportEndsFirst()
{
    let name   = String.from("a")
    let report = Report{name.toString()}
    discard report.text.count
}
