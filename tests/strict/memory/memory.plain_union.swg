#global #[Swag.StrictSafety]
#global private

using Core

// Nothing tells which field of a union without a tag was written last. A number takes all bytes, and any other field can be an address that nobody
// made.
alias Code = func(x: *s32)->s32

interface ITalk
{
    mtd talk()->u32
}

enum Kind: u8
{
    One
    Two
}

union Shown
{
    address: u64
    #[Swag.View]
    shown: *const s32
}

union Text
{
    address: [2] u64
    #[Swag.View]
    shown: string
}

union Talk
{
    address: [2] u64
    #[Swag.View]
    shown: ITalk
}

union Dynamic
{
    address: [2] u64
    #[Swag.View]
    shown: any
}

union Run
{
    address: u64
    code:    Code
}

union Small
{
    number: u32
    flag:   bool
    kind:   Kind
    letter: rune
}

struct Inner
{
    #[Swag.View]
    shown: *const s32
}

union Deep
{
    address: u64
    inner:   Inner
}

// Only its type writes 'count', which the trusted code of the type can believe.
struct Kept
{
    readonly count: u64
}

struct Hidden
{
    private count: u64
}

union Forged
{
    number: u64
    kept:   Kept
    hidden: Hidden
    list:   [1] Kept
}

struct Lent
{
    using raw: Shown
    more:      u32
}

struct Point
{
    x: f32
    y: f32
}

union Numbers
{
    whole: u64
    point: Point
    pair:  struct {first: u32, last: u32}
    parts: [2] u32
    real:  f64
}

func ofPointer(n: u64)->s32 { let r = Shown{address: n}
    return deref r.shown }                   // swc-expected-error {{strict_err_untrusted_operation}}
func ofText(n: u64)->u8 { let r = Text{address: [n, n]}
    return r.shown[0] }                      // swc-expected-error {{strict_err_untrusted_operation}}
func ofInterface(n: u64)->u32 { let r = Talk{address: [n, n]}
    return r.shown.talk() }            // swc-expected-error {{strict_err_untrusted_operation}}
func ofDynamic(n: u64)->bool { let r = Dynamic{address: [n, n]}
    return r.shown is s32 }          // swc-expected-error {{strict_err_untrusted_operation}}
func ofCode(n: u64)->s32 { let r = Run{address: n}
    var x = 3_s32
    return r.code(ref x) }         // swc-expected-error {{strict_err_untrusted_operation}}
func ofFlag(n: u32)->bool { let r = Small{number: n}
    return r.flag }                             // swc-expected-error {{strict_err_untrusted_operation}}
func ofKind(n: u32)->Kind { let r = Small{number: n}
    return r.kind }                             // swc-expected-error {{strict_err_untrusted_operation}}
func ofLetter(n: u32)->rune { let r = Small{number: n}
    return r.letter }                         // swc-expected-error {{strict_err_untrusted_operation}}
func ofInner(n: u64)->s32 { let r = Deep{address: n}
    return deref r.inner.shown }                // swc-expected-error {{strict_err_untrusted_operation}}
func ofReadOnly(n: u64)->Kept { let r = Forged{number: n}
    return r.kept }                        // swc-expected-error {{strict_err_untrusted_operation}}
func ofPrivate(n: u64)->Hidden { let r = Forged{number: n}
    return r.hidden }                     // swc-expected-error {{strict_err_untrusted_operation}}
func ofList(n: u64)->Kept { let r = Forged{number: n}
    return r.list[0] }                         // swc-expected-error {{strict_err_untrusted_operation}}
func ofLent(r: *Lent)->s32 => deref r.shown     // swc-expected-error {{strict_err_untrusted_operation}}
func byWith(r: *Shown)->s32 { with r { return deref .shown } }                                    // swc-expected-error {{strict_err_untrusted_operation}}
func byAddress(r: *Shown)->s32 { let p = ref r.shown     // swc-expected-error {{strict_err_untrusted_operation}}
    return deref deref p }
func byParts(r: Shown)->s32 { let {address, shown} = r     // swc-expected-error {{strict_err_untrusted_operation}}
    discard address
    return deref shown }

// Right: the numbers, whichever was written.
func readsNumbers(r: *Numbers)->f32
{
    r.whole     = 4
    r.parts[0]  = 1
    r.pair.last = 2
    return r.point.x + cast(f32, r.real)
}

func readsAddress(r: *Shown)->u64 => r.address

func readsKnown(value: *const s32)->s32
{
    let r = Shown{shown: value}
    #[Swag.Trusted("The line above wrote this field")]
    { return deref r.shown }
}

// A whole copy preserves the possible view of the input without selecting a field.
func copyShown(value: Shown)->Shown => value
func forwardShown(value: Shown)->Shown => copyShown(value)

func copiesLocal()->Shown
{
    var local = 42_s32
    let source = Shown{shown: ref local}
    return forwardShown(source)     // swc-expected-error {{strict_err_escaping_view}}
}

func keepsLocal()->Shown
{
    var local = 42_s32
    return Shown{shown: ref local}     // swc-expected-error {{strict_err_escaping_view}}
}

func readsAfterCopy(source: Shown)->s32
{
    let copied = copyShown(source)
    return deref copied.shown     // swc-expected-error {{strict_err_untrusted_operation}}
}

// A copy in another branch does not account for the view that a call returned.
func copiesOrReturns(given: Shown, copyLocal: bool)->Shown
{
    if copyLocal
    {
        var local = 42_s32
        let source = Shown{shown: ref local}
        return copyShown(source)     // swc-expected-error {{strict_err_escaping_view}}
    }

    return given
}

// A later call can write the same result without receiving the local view.
func copiesEither(given: Shown, copyLocal: bool)->Shown
{
    if copyLocal
    {
        var local = 42_s32
        let source = Shown{shown: ref local}
        return copyShown(source)     // swc-expected-error {{strict_err_escaping_view}}
    }

    return copyShown(given)
}

struct Wrapped
{
    raw: Shown
}

func copiesWrapped(value: Wrapped)->Wrapped => value

func copiesLocalNested()->Wrapped
{
    var local = 42_s32
    let source = Wrapped{raw: {shown: ref local}}
    return copiesWrapped(source)     // swc-expected-error {{strict_err_escaping_view}}
}

// The return copies the same view that the call wrote in one arm of the choice.
func copiesEitherExpression(given: Shown, copyLocal: bool)->Shown
{
    var local = 42_s32
    let source = Shown{shown: ref local}
    return copyLocal ? copyShown(source) : copyShown(given)     // swc-expected-error {{strict_err_escaping_view}}
}

// Each arm shows its own local object.
func copiesIndependentArms(chooseFirst: bool)->Shown
{
    var first, second: s32
    let a = Shown{shown: ref first}
    let b = Shown{shown: ref second}
    return chooseFirst ? copyShown(a) : copyShown(b)     // swc-expected-error {{strict_err_escaping_view}} swc-expected-error {{strict_err_escaping_view}}
}
