#global #[Swag.StrictSafety]
#global private

using Core

// What the compiler does itself with an address, one case for each function without a Swag body. An address without a bound, or bytes that no type
// shows, is for trusted code. What is proven, or harms nothing, is not.
struct Plain { x: s32 }
struct Holder { list: Array!{u8} }
struct Counted { x: s32 }
impl Counted
{
    mtd opPostCopy() { .x += 1 }
    mtd opPostMove() { .x += 1 }
}
alias Lanes   = #simd [4] u32
alias Bytes16 = #simd [16] u8

func gathers(p: [*] const s32, i: Lanes)->#simd [4] s32 => Swag.vecGather(p, i)     // swc-expected-error {{strict_err_untrusted_operation}}
func sumsBytes(r: *[2, 16] u32, p: [*] const u8, w: *const ([64] s8)) { Swag.vecWeightedByteSums(r, p, w, 100) }     // swc-expected-error {{strict_err_untrusted_operation}}
func multipliesByte(r: *u8, f: *const ([4] u64)) { Swag.vecCarrylessMul2XorPair(r, f, f, 0, 0) }     // swc-expected-error {{strict_err_untrusted_operation}}
func multiplies(r: *[4] u64, f: *const ([4] u64)) { Swag.vecCarrylessMul2XorPair(r, f, f, 0, 0) }
func multipliesHalf(r: *[8] u64, f: *const ([4] u64)) { Swag.vecCarrylessMul2XorQuad(r, f, f, 0, 0) }     // swc-expected-error {{strict_err_untrusted_operation}}
func multipliesFour(r: *[8] u64, f: *const ([8] u64)) { Swag.vecCarrylessMul2XorQuad(r, f, f, 0, 0) }
func addsProducts(r: *[4] u64, p: *const ([256] u8), f: *const ([32] u64), s: Bytes16) { Swag.vecCarrylessProductSum16(r, p, f, s) }
func addsProductsShort(r: *[4] u64, p: *const ([255] u8), f: *const ([32] u64), s: Bytes16) { Swag.vecCarrylessProductSum16(r, p, f, s) }     // swc-expected-error {{strict_err_untrusted_operation}}
func multipliesOwn()->u64 { var r, f: [4] u64
    Swag.vecCarrylessMul2XorPair(ref r, ref f, ref f, 0, 0)
    return r[0] }
func multipliesView(r: [*] u64, f: *const ([4] u64)) { Swag.vecCarrylessMul2XorPair(r, f, f, 0, 0) }     // swc-expected-error {{strict_err_untrusted_operation}}

func copies(d: [*] u8, s: [*] const u8) { Swag.memcpy(d, s, 100) }     // swc-expected-error {{strict_err_untrusted_operation}}
func moves(d: [*] u8, s: [*] const u8) { Swag.memmove(d, s, 100) }     // swc-expected-error {{strict_err_untrusted_operation}}
func fills(d: [*] u8) { Swag.memset(d, 0, 100) }                       // swc-expected-error {{strict_err_untrusted_operation}}
func compares(d: [*] u8)->s32 => Swag.memcmp(d, d, 100)                // swc-expected-error {{strict_err_untrusted_operation}}
func fillsOwn()->u8 { var d: [4] u8
    Swag.memset(ref d, 0, 4)
    return d[0] }
func fillsPast()->u8 { var d: [4] u8
    Swag.memset(ref d[1], 0, 4)     // swc-expected-error {{strict_err_untrusted_operation}}
    return d[0] }

// Reads nothing: the processor drops an address that it cannot follow.
func prepares(d: [*] u8) { Swag.prefetch(d) }

func adds(d: [*] u32)->u32  => Swag.atomicAdd(d, 1)                           // swc-expected-error {{strict_err_untrusted_operation}}
func masks(d: [*] u32)->u32 => Swag.atomicAnd(d, 1) + Swag.atomicOr(d, 1) + Swag.atomicXor(d, 1)     // swc-expected-error {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}}
func loads(d: [*] u32)->u32 => Swag.atomicLoad(d)                             // swc-expected-error {{strict_err_untrusted_operation}}
func stores(d: [*] u32) { Swag.atomicStore(d, 1) }                            // swc-expected-error {{strict_err_untrusted_operation}}
func exchanges(d: [*] u32)->u32    => Swag.atomicExchange(d, 1)               // swc-expected-error {{strict_err_untrusted_operation}}
func exchangesIf(d: [*] u32)->u32  => Swag.atomicCompareExchange(d, 1, 2)     // swc-expected-error {{strict_err_untrusted_operation}}
func loadsFar(d: [..] u32)->u32    => Swag.atomicLoad(d.buffer + 1000)        // swc-expected-error {{strict_err_untrusted_operation}}
func addsOne(d: *u32)->u32         => Swag.atomicAdd(d, 1)
func addsElement(d: [..] u32)->u32 => Swag.atomicAdd(ref d[1], 1)

func multipliesWide(d: [*] u64)->u64                    => Swag.mulWide(1, 2, d)     // swc-expected-error {{strict_err_untrusted_operation}}
func multipliesWideOne(d: *u64)->u64                    => Swag.mulWide(1, 2, d)
func views(d: [*] u8)->[..] u8 where result from d      => Swag.makeSlice(d, 100)              // swc-expected-error {{strict_err_untrusted_operation}}
func names(d: [*] const u8)->string where result from d => Swag.makeString(d, 100)             // swc-expected-error {{strict_err_untrusted_operation}}
func boxes(d: *u8, t: *const Swag.TypeInfo)->any where result from d => Swag.makeAny(d, t)     // swc-expected-error {{strict_err_untrusted_operation}}

// Every later call reads the context, until another one replaces it.
func setsContext(c: *Swag.Context) { Swag.setContext(c) }     // swc-expected-error {{strict_err_untrusted_operation}}

// The compiler ends each object, and copies or moves it: only trusted code does it out of this order.
func drops(d: *Holder) where ends d { Swag.drop(d) }     // swc-expected-error {{strict_err_untrusted_operation}}
func dropsOwn() { var d: Holder
    d.list.add(1)
    Swag.drop(ref d) }     // swc-expected-error {{strict_err_untrusted_operation}}
func startsCopy(d: *Counted) { Swag.postCopy(d) }        // swc-expected-error {{strict_err_untrusted_operation}}
func startsMoved(d: *Counted) { Swag.postMove(d) }       // swc-expected-error {{strict_err_untrusted_operation}}
func dropsNumbers(d: *Plain) { Swag.drop(d) }
func startsMany(d: *Plain) { Swag.init(d, 100) }     // swc-expected-error {{strict_err_untrusted_operation}}
func startsBlock(d: [*] Plain) { Swag.init(d) }      // swc-expected-error {{strict_err_untrusted_operation}}
func startsPast()->s32 { var d: [4] Plain
    Swag.init(ref d, 5)     // swc-expected-error {{strict_err_untrusted_operation}}
    return d[0].x }
func startsAll()->s32 { var d: [4] Plain
    Swag.init(ref d, 4)
    return d[0].x }
func starts(d: *Plain) { Swag.init(d) }

func inTrusted(d: [*] u32)->u32
{
    #[Swag.Trusted("The caller has one")]
    { return Swag.atomicLoad(d) }
}
