#global private

// A function wins only when it takes each argument at least as directly as every other one. The written
// order of the arguments never chooses.

func split(a: s64, b: s32) { discard a
    discard b }     // swc-expected-note@* {{could refer to a function 'split'}}
func split(a: s32, b: s64) { discard a
    discard b }

#test
{
    let v = 0_s32
    split(v, v)     // swc-expected-error {{sema_err_ambiguous_symbol}}
}

#test
{
    let v = 0_s32
    split(b: v, a: v)     // swc-expected-error {{sema_err_ambiguous_symbol}}
}

// One that takes each argument as directly as the two others do ends the tie.
#[Swag.ConstExpr]
{
    func settled(a: s64, b: s32)->s32
    {
        discard a
        discard b
        return 1
    }
    func settled(a: s32, b: s64)->s32
    {
        discard a
        discard b
        return 2
    }
    func settled(a: s32, b: s32)->s32
    {
        discard a
        discard b
        return 3
    }
}

#assert(settled(0_s32, 0_s32) == 3)
#assert(settled(b: 0_s32, a: 0_s32) == 3)

// Being generic only counts when the arguments tell nothing apart.
func generic(a: s32, b: s64) { discard a
    discard b }     // swc-expected-note@* {{could refer to a function 'generic'}}
func generic!{T}(a: s64, b: T) { discard a
    discard b }

#[Swag.ConstExpr]
{
    func plain(a, b: s32)->s32
    {
        discard a
        discard b
        return 1
    }
    func plain!{T}(a: s32, b: T)->s32
    {
        discard a
        discard b
        return 2
    }
}

#assert(plain(0_s32, 0_s32) == 1)

#test
{
    let v = 0_s32
    let w = 0_s64
    generic(v, w)
    generic(v, v)     // swc-expected-error {{sema_err_ambiguous_symbol}}
}

struct Grid { value: s32 }

impl Grid
{
    // An operator with more than one argument follows the same rule.
    mtd opIndexSet(index: s64, value: s32) { .value = cast(s32, index) + value }     // swc-expected-note@* {{could refer to a function 'opIndexSet'}}
    mtd opIndexSet(index: s32, value: s64) { .value = index + cast(s32, value) }
}

#test
{
    var grid = Grid{}
    let v    = 0_s32
    grid[v] = v     // swc-expected-error {{sema_err_ambiguous_symbol}}
}

// The two forms of a '#fwd' declaration are one function, which a mixed call can name in any order.
struct Held { value: s32 }

func forwarded(a: #fwd Held, b: #fwd Held) { discard a
    discard b }

#test
{
    let named = Held{1}
    forwarded(named, Held{2})
    forwarded(b: named, a: Held{2})
}

// A large set looks first at the functions whose first parameter has the type of the first argument. It still
// reports the one that takes a later argument more directly.
struct K00 {}
struct K01 {}
struct K02 {}
struct K03 {}
struct K04 {}
struct K05 {}
struct K06 {}
struct K07 {}
struct K08 {}
struct K09 {}
struct K10 {}
struct K11 {}
struct K12 {}
struct K13 {}
struct K14 {}
struct K15 {}
struct K16 {}
struct K17 {}
struct K18 {}
struct K19 {}
struct K20 {}
struct K21 {}
struct K22 {}
struct K23 {}
struct K24 {}
struct K25 {}
struct K26 {}
struct K27 {}
struct K28 {}
struct K29 {}
struct K30 {}
struct K31 {}

func large(a: s32, b: s64) { discard a
    discard b }     // swc-expected-note@* {{could refer to a function 'large'}}
func large(a: s64, b: s32) { discard a
    discard b }
func large(a: K00) { discard a }
func large(a: K01) { discard a }
func large(a: K02) { discard a }
func large(a: K03) { discard a }
func large(a: K04) { discard a }
func large(a: K05) { discard a }
func large(a: K06) { discard a }
func large(a: K07) { discard a }
func large(a: K08) { discard a }
func large(a: K09) { discard a }
func large(a: K10) { discard a }
func large(a: K11) { discard a }
func large(a: K12) { discard a }
func large(a: K13) { discard a }
func large(a: K14) { discard a }
func large(a: K15) { discard a }
func large(a: K16) { discard a }
func large(a: K17) { discard a }
func large(a: K18) { discard a }
func large(a: K19) { discard a }
func large(a: K20) { discard a }
func large(a: K21) { discard a }
func large(a: K22) { discard a }
func large(a: K23) { discard a }
func large(a: K24) { discard a }
func large(a: K25) { discard a }
func large(a: K26) { discard a }
func large(a: K27) { discard a }
func large(a: K28) { discard a }
func large(a: K29) { discard a }
func large(a: K30) { discard a }
func large(a: K31) { discard a }

#test
{
    let v = 0_s32
    large(v, v)     // swc-expected-error {{sema_err_ambiguous_symbol}}
}
