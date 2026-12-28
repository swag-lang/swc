#global private

#[Swag.Strict]
alias CoalescingFirstPointer  = *const u32

#[Swag.Strict]
alias CoalescingSecondPointer = *const u32

func differentCoalescingAliases(first: CoalescingFirstPointer, second: CoalescingSecondPointer)
{
    let chosen = first orelse second     // swc-expected-error {{sema_err_cannot_cast}}
}

enum EnumArrayNoImplicitCast: u8
{
    First
    Second
}

var enumArrayRawValue: u8 = EnumArrayNoImplicitCast.Second     // swc-expected-error {{sema_err_cannot_cast}}

const CannotCastSwitchPointerValues = [11, 22]
const CannotCastSwitchPointerBytes  = ['x'_u8, 'y'_u8]

#test
{
    let cfg = Swag.compiler().getBuildCfg()
    #assert(#typeof(cfg) == maybe *Swag.Build.Config)
}

#test
{
    const bad: [2] u16 = [
        0_u16,
        true     // swc-expected-error {{sema_err_cannot_cast}}
        ]
}

#test
{
    const bad: [1, 2] u16 = [
        [
            0_u16,
            true     // swc-expected-error {{sema_err_cannot_cast}}
        ]
        ]
}

#test
{
    var value: s64     = 0
    var data:  [2] s32 = [10, 20]
    let ptr            = cast([*] s32, ref data[0])
    value += ptr     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    var data: [2] s32 = [10, 20]
    var ptr           = cast([*] s32, ref data[0])
    let other         = ptr + 1
    ptr -= other     // swc-expected-error {{sema_err_cannot_cast}}
}

#[Swag.Strict]
alias CannotCastOpCastStrictS32 = s32

struct CannotCastOpCastBox {}

impl CannotCastOpCastBox
{
    #[Swag.Implicit]
    mtd const opCast()->CannotCastOpCastStrictS32
    {
        return cast(CannotCastOpCastStrictS32, 12)
    }
}

func consumeCannotCastRawS32(value: s32) { discard value }

#test
{
    var box: CannotCastOpCastBox
    consumeCannotCastRawS32(box)     // swc-expected-error {{sema_err_cannot_cast}}
}

alias CannotCastExactDigest = [16] u8

func consumeCannotCastExact4(values: [4] s32) { discard values }

func consumeCannotCastExactDigest(digest: CannotCastExactDigest) { discard digest }

func consumeCannotCastExactGrid(grid: [2, 3] s16) { discard grid }

#test
{
    var values: [4] s32        = [1, 2, 3, 4]
    let view:   [..] const s32 = cast([..] const s32, values)
    consumeCannotCastExact4(view)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    switch ref CannotCastSwitchPointerValues[0]
    {
    case ref CannotCastSwitchPointerBytes[0]:     // swc-expected-error {{sema_err_cannot_cast}}
        break
    default:
        break
    }
}

#test
{
    // A '#move' parameter only binds a move reference formed with '#move': a plain address must not match.
    struct MoveBindVec { x: s32 }
    func takeMoveBind(v: #move MoveBindVec) { discard v }
    var value: MoveBindVec
    takeMoveBind(ref value)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    // An invalid scalar fill of an array must report the element cast failure
    // (it used to be silently swallowed by the runtime-array-fill setup).
    var values: [2] *s32 = 12     // swc-expected-error {{sema_err_cannot_cast}}
}

// ----------------------------------------------------------------------------
// Limits of nullable flow narrowing: outside a proven-non-null region, binding a
// nullable pointer to a non-null parameter stays a cast error.

struct NarrowLimitNode { value: s32 }
func narrowLimitTakes(p: *NarrowLimitNode) { discard p }

#test
{
    // The else branch of a truthiness guard is exactly where the value IS null.
    var p: maybe *NarrowLimitNode
    if p {}
    else
    {
        narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
    }
}

#test
{
    // A guard whose branch does not terminate proves nothing afterwards.
    var p: maybe *NarrowLimitNode
    if p {}
    narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
}

#test
{
    // Reassigning from a nullable source re-nullifies inside the guarded block.
    var storage: NarrowLimitNode
    var p:       maybe *NarrowLimitNode = ref storage
    if p
    {
        p = null
        narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
    }
}

#test
{
    // Taking the address of the guarded variable drops its narrowing.
    var storage: NarrowLimitNode
    var p:       maybe *NarrowLimitNode = ref storage
    if p
    {
        let pp = ref p
        deref pp = null
        narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
    }
}

#test
{
    // A loop body that reassigns the variable cannot rely on an outer guard: the
    // reassignment flows back through the loop's back edge.
    var storage: NarrowLimitNode
    var p:       maybe *NarrowLimitNode = ref storage
    var i = 0
    if p
    {
        while i < 2
        {
            narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
            p = null
            i += 1
        }
    }
}

#test
{
    // A defer body runs at scope exit: narrowing at the declaration point does not hold.
    var storage: NarrowLimitNode
    var p:       maybe *NarrowLimitNode = ref storage
    if p
    {
        defer narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
    }
}

#test
{
    // `a or b` proves nothing about either operand when taken.
    var p, q: maybe *NarrowLimitNode
    if p or q
    {
        narrowLimitTakes(p)     // swc-expected-error {{sema_err_cannot_cast}}
    }
}

struct CastTriple
{
    a, b, c: u8
}

// Larger elements could leave some bytes out: the count of a slice is only known when the program runs.
#test
{
    let bytes:   [..] const u8         = [1, 2, 3, 4]
    let triples: [..] const CastTriple = [{1, 2, 3}, {4, 5, 6}]
    discard cast([..] const u32, bytes)       // swc-expected-error {{sema_err_cannot_cast}}
    discard cast([..] const u16, triples)     // swc-expected-error {{sema_err_cannot_cast}}
}
