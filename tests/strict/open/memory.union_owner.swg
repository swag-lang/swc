#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: the words of the text go where the rows had `source`, and count as an address that this field shows. The program
// must be accepted.

struct Rows
{
    list: Array!{u64}
    #[Swag.View]
    source: maybe *const u64
}

enum Kind
{
    List
    Text
}

union Content(Kind)
{
    case .List:
    rows: Rows
    case .Text:
    text: String
}

func setText(content: *Content)
    where ends content
{
    deref content = .Text{String.from("x")}
}

// Accepted today: the case stays.
func setList(content: *Content)
    where ends content
{
    deref content = .List{Rows{}}
}
