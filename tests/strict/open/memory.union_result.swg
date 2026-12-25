#global #[Swag.StrictSafety]
#global private
using Core

// Hole: the address of a value of a case that a function returns does not end when the union gets another case.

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

public func nameOf(shape: *Shape)->maybe *String
    where result from shape
{
    return shape.value is .Name ? ref shape.name : null
}

func anotherCaseAfter(shape: *Shape)
    where ends shape
{
    let name = nameOf(shape)
    deref shape = Shape{}
    if name
    {
        discard name.isEmpty()     // swc-expected-error {{strict_err_ended_view}}
    }
}
