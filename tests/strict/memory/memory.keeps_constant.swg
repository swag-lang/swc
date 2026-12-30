#global #[Swag.StrictSafety]
#global private
using Core

// A call that keeps a constant keeps nothing that an end can reach: `ends any` leaves the field as it was.

struct Term
{
    text:  String
    shown: string
}

impl Term
{
    mtd opDrop() { discard me }
}

struct Query
{
    terms: Array!{Term}
}

func keepInTerms(query: *Query, text: string)
    where query.terms keeps text
    where ends any Term
{
    discard query
    discard text
}

// The element can own the text that it shows, and the call can end any element.
func keepParameter(text: string)
{
    var query: Query
    keepInTerms(ref query, text)     // swc-expected-error {{strict_err_ended_view}}
}

func keepOneOfTwo(text: string, flag: bool)
{
    var query: Query
    var shown: string = "name"
    if flag
    {
        shown = text
    }

    keepInTerms(ref query, shown)     // swc-expected-error {{strict_err_ended_view}} {{strict_err_shared_argument}}
}

// The second call keeps a constant, and the field can still show what the first one kept.
func constantAfterParameter(text: string)
{
    var query: Query
    keepInTerms(ref query, text)
    keepInTerms(ref query, "name")     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a literal ends with nothing.
func keepLiteral()
{
    var query: Query
    keepInTerms(ref query, "name")
}

// Right: the same with a local that only has a constant, and with two calls.
func keepConstantLocal()
{
    var query: Query
    let text: string = "name"
    keepInTerms(ref query, text)
    keepInTerms(ref query, "other")
}
