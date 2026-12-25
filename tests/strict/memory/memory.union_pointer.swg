#global #[Swag.StrictSafety]
#global private
using Core

// A pointer to the value of a case ends when the union gets another case, whatever this value is.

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

func numberToName()
{
    var shape: Shape
    shape.value = .Number{1}
    let number = ref shape.number
    shape.value  = .Name{String.from("a")}
    deref number = 3     // swc-expected-error {{strict_err_ended_view}}
}

func numberToNothing()
{
    var shape: Shape
    shape.value = .Number{1}
    let number = ref shape.number
    shape        = Shape{}
    deref number = 3     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the case stays.
func sameCase()
{
    var shape: Shape
    shape.value = .Number{1}
    let number = ref shape.number
    deref number = 3
    shape.value  = .Name{String.from("a")}
}
