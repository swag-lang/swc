#global #[Swag.StrictSafety]
#global private
using Core

// Replacing the list case with owned text leaves no view of the old rows. The text may occupy
// the same bytes as the source pointer, but it does not carry that pointer.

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

// Right: replacing the list case with another list also ends the old rows.
func setList(content: *Content)
    where ends content
{
    deref content = .List{Rows{}}
}
