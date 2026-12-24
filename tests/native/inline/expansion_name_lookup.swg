#global private

// The body of a macro or an inlined function finds the names of its declaration first, whatever
// the call site names its enum members, its locals and its fields.

enum Family
{
    Swag
    Tools
    Spare
    count
}

namespace Workshop
{
    const Tools = 7

    func weigh(value: s32)->s32 => value * 10

    namespace Bench
    {
        #[Swag.Macro]
        func toolCount()->s32
        {
            return Tools
        }

        #[Swag.Macro]
        func weighed(value: s32)->s32
        {
            return weigh(value)
        }
    }
}

#[Swag.Macro]
func checkedByMacro(value: s32)->s32
{
    #static if #safety(Swag.SafetyWhat.BoundCheck)
    {
        Swag.require(value >= 0)
    }

    return cast(s32, Swag.U8.Max) + value
}

#[Swag.Mixin]
func checkedByMixin(value: s32)->s32
{
    return cast(s32, Swag.U8.Max) + value
}

#[Swag.Inline]
func checkedInline(value: s32)->s32
{
    return cast(s32, Swag.U8.Max) + value
}

#[Swag.Macro]
func evaluate(value: #code->s32)->s32
{
    return #inject(value)
}

#[Swag.Macro]
func onSpare(family: Family, stmt: #code)
{
    switch family
    {
    case .Spare: #inject(stmt)
    default:     break
    }
}

struct Counter
{
    count: s32
}

impl Counter
{
    #[Swag.Macro]
    mtd const doubled()->s32
    {
        return twice(.count)
    }
}

func twice!{T}(value: T)->T => value + value

func spare()->Family { return .Spare }

struct Shelf
{
    Swag:  s32 = 1
    Tools: s32 = 2
}

struct Cabinet
{
    using shelf: Shelf
}

impl Cabinet
{
    mtd const total()->s32
    {
        return checkedByMacro(.Tools) + Workshop.Bench.toolCount()
    }
}

// An enum 'switch' at the call site lends its members to none of the expanded bodies.
#test
{
    var total  = 0
    let family = spare()
    switch family
    {
    case .Spare:
        total += checkedByMacro(1)
        total += checkedByMixin(1)
        total += checkedInline(1)
        total += Workshop.Bench.toolCount()
    default: break
    }

    Swag.require(total == 3 * 256 + 7)
}

// The code of a 'case' itself keeps the ordinary meaning of a bare name.
#test
{
    let family = spare()
    switch family
    {
    case .Spare: Swag.require(Swag.U8.Max == 255)
    default:     Swag.require(false)
    }
}

// Code injected under the macro's own 'switch' is not under that 'switch'.
#test
{
    var ran = false
    onSpare(spare())
    {
        ran = Swag.U8.Max == 255
    }

    Swag.require(ran)
}

// Injected code stays under the 'switch' it is written in.
#test
{
    let family = spare()
    var value: s32
    switch family
    {
    case .Spare: value = evaluate(family == .Spare ? 5 : 6)
    default:     break
    }

    Swag.require(value == 5)
}

// A leading dot of the macro body names the receiver, not the enum of the caller's 'switch'.
#test
{
    let counter = Counter{count: 21}
    let family  = spare()
    var value: s32
    switch family
    {
    case .Spare: value = counter.doubled()
    default:     break
    }

    Swag.require(value == 42)
}

// Locals of the call site.
#test
{
    let total = shadowedByLocals()
    Swag.require(total == 3 + 255 + 1 + 255 + 2 + 7)
}

func shadowedByLocals()->s32
{
    let Swag  = 1
    let Tools = 2
    let named = checkedByMacro(Swag) + checkedInline(Tools)
    return named + Workshop.Bench.toolCount() + Swag + Tools
}

// A function of an outer namespace, against a local with its name.
#test
{
    let weigh = 4
    Swag.require(Workshop.Bench.weighed(weigh) == 40)
}

// Fields brought in by 'using', from a method and a 'with'.
#test
{
    var cabinet: Cabinet
    Swag.require(cabinet.total() == 255 + 2 + 7)

    with cabinet
    {
        .Tools = 3
        Swag.require(checkedByMacro(.Tools) + Workshop.Bench.toolCount() == 255 + 3 + 7)
    }
}

// Enum members brought in by 'using'.
#test
{
    let total = shadowedByUsing()
    Swag.require(total == 255 + 1 + 7)
}

func shadowedByUsing()->s32
{
    using Family
    return checkedByMacro(1) + Workshop.Bench.toolCount()
}
