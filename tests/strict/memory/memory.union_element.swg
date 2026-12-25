#global #[Swag.StrictSafety]
#global private
using Core

// Right: the address is taken after the assignment that chose the case. A number is not a view, whatever the other case has there.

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

func takenAfter(shapes: *Array!{Shape})
    where ends shapes
{
    let shape = ref shapes[0]
    shape.value = .Number{1}
    let number = ref shape.number
    discard deref number
}

// Wrong: it is taken before.
func takenBefore(shapes: *Array!{Shape})
    where ends shapes
{
    let shape = ref shapes[0]
    shape.value = .Number{1}
    let number = ref shape.number
    shape.value = .None
    discard deref number     // swc-expected-error {{strict_err_ended_view}}
}
