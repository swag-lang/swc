#global #[Swag.StrictSafety]
#global private
using Core

// Another case of a tagged union ends what the first one had.

enum ShapeKind
{
    None
    Name
    Number
}

struct Shape
{
    using value: union(ShapeKind)
    {
        case .Name:   name:   String
        case .Number: number: u32
    } = .None
}

func anotherCase()
{
    var shape: Shape
    shape.value = .Name{String.from("a")}
    let text = shape.name.toString()
    shape.value = .Number{1}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the case stays while the view is used.
func sameCase()
{
    var shape: Shape
    shape.value = .Name{String.from("a")}
    let text = shape.name.toString()
    discard text.count
    shape.value = .Number{1}
}
