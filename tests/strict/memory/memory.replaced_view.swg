#global #[Swag.StrictSafety]
#global private
using Core

// Right functions: the owner ends when nothing shows its storage any more, or on a path where the view was not taken.

struct Plain
{
    #[Swag.View]
    text: string = ""
}

struct Report
{
    #[Swag.View]
    text: string = ""
}

impl Report
{
    mtd opDrop()
    {
        discard .text.count
    }
}

func fieldReplaced()
{
    var name  = String.from("a")
    var plain = Plain{name.toString()}
    plain.text = ""
    name.clear()
    discard plain.text.count
}

func fieldReplacedBeforeADrop()
{
    var name   = String.from("a")
    var report = Report{name.toString()}
    report.text = ""
    name.clear()
}

func valueReplacedBeforeADrop()
{
    var name   = String.from("a")
    var report = Report{name.toString()}
    report = Report{}
    name.clear()
}

func returnedBeforeTheDefer(name: *String, isFirst: bool)->string
    where result from name
    where ends name
{
    if isFirst
    {
        return name.toString()
    }

    defer name.clear()
    return ""
}

func oneOrTheOther(name: *String, isFirst: bool)->string
    where result from name
    where ends name
{
    var text = ""
    if isFirst
    {
        text = name.toString()
    }
    else
    {
        name.clear()
    }

    return text
}

func notReplaced()
{
    var name   = String.from("a")
    let report = Report{name.toString()}
    name.clear()     // swc-expected-error {{strict_err_ended_view}}
    discard name.length
}
