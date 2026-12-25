#global #[Swag.StrictSafety]
#global private
using Core

// The address of a value of a case that a function returns ends when the union gets another case.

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
    if name     // swc-expected-error {{strict_err_ended_view}}
    {
        discard name.isEmpty()
    }
}

// Right: the address is taken again after the assignment, and the first one is not read any more.
func takenAgain(shape: *Shape)->bool
    where ends shape
{
    let before = nameOf(shape)
    let result = before ? before.isEmpty() : false
    deref shape = Shape{}
    let after = nameOf(shape)
    return after ? after.isEmpty() : result
}

struct Named
{
    label: String
    shape: Shape
}

public func labelOf(named: *Named)->*String
    where result from named.label
{
    return ref named.label
}

// Right: the name is beside the union, and not in it.
func besideUnion(named: *Named)->bool
    where ends named.shape
{
    let label = labelOf(named)
    named.shape = Shape{}
    return label.isEmpty()
}
