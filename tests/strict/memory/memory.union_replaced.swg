#global #[Swag.StrictSafety]
#global public
using Core

// A value with a tagged union that is replaced ends what its cases have, also when they have nothing to drop.

enum Kind { None, Name, Number }

struct Shape
{
    public using value: union(Kind)
    {
        case .Name:   name:   String
        case .Number: number: u32
    } = .None
}

struct Plain
{
    public using value: union(Kind)
    {
        case .Name:   letter: u32
        case .Number: count:  u64
    } = .None
}

func anotherCase()
{
    var shape: Shape
    shape.value = .Number{2}
    let number = ref shape.number
    shape.value = .Name{String.from("a")}
    discard deref number     // swc-expected-error {{strict_err_ended_view}}
}

func change(shape: *Shape)
{
    shape.value = .Name{String.from("a")}     // swc-expected-error {{strict_err_missing_clause}}
}

func changeAll(shape: *Shape)
{
    deref shape = Shape{}     // swc-expected-error {{strict_err_missing_clause}}
}

func changeRead(shape: *Shape)->u32
    where ends shape
{
    if Swag.kindOf(shape.value) != .Number
    {
        return 0
    }

    let number = ref shape.number
    deref shape = Shape{}
    return deref number     // swc-expected-error {{strict_err_ended_view}}
}

func replaced()
{
    var plain: Plain
    plain.value = .Number{2}
    let number = ref plain.count
    plain = Plain{}
    discard deref number     // swc-expected-error {{strict_err_ended_view}}
}

func anotherPlain()
{
    var plain: Plain
    plain.value = .Number{2}
    let number = ref plain.count
    plain.value = .Name{1}
    discard deref number     // swc-expected-error {{strict_err_ended_view}}
}

func setPlain(plain: *Plain)
{
    plain.value = .Name{1}     // swc-expected-error {{strict_err_missing_clause}}
}

func setElement(all: *Array!{Plain}, value: Plain)
{
    all[0] = value     // swc-expected-error {{strict_err_missing_clause}}
}

struct HiddenShape
{
    using value: union(Kind)
    {
        case .Name:   name:   String
        case .Number: number: u32
    } = .None
}

// Right: nothing shows the union.
func changeHidden(shape: *HiddenShape)
{
    shape.value = .Name{String.from("a")}
}

func changeHiddenWhileHeld(shape: *HiddenShape)->u32
{
    if Swag.kindOf(shape.value) != .Number
    {
        return 0
    }

    let number = ref shape.number
    changeHidden(shape)
    return deref number     // swc-expected-error {{strict_err_ended_view}}
}

struct HiddenHolder
{
    shapes: Array!{HiddenShape}
    shape:  HiddenShape
}

// Right: nothing shows the shapes.
func changeInside(holder: *HiddenHolder)
{
    holder.shape = HiddenShape{}
}

func changeInsideWhileHeld(holder: *HiddenHolder)->u32
{
    if Swag.kindOf(holder.shape.value) != .Number
    {
        return 0
    }

    let number = ref holder.shape.number
    changeInside(holder)
    return deref number     // swc-expected-error {{strict_err_ended_view}}
}
