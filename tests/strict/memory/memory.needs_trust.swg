#global #[Swag.StrictSafety]
#global private

using Core

// 'Swag.NeedsTrust' says that the callers answer for a call: strict code makes it, or takes the address of the function, only in trusted code.

const Reason = "it reads too much"

#[Swag.NeedsTrust("'count' numbers are read from 'data'")]
func sums(data: [*] const u8, count: u64)->u64 { discard data; return count }
#[Swag.NeedsTrust("the number is not written")]
func opens()->u64 => 5
#[Swag.NeedsTrust(Reason)]
#[Swag.Inline]
func opensInline()->u64 => 5
#[Swag.NeedsTrust("the value is not written")]
func opensAs!{T}(value: T)->T => value
#[Swag.NeedsTrust("the value is not written")]
#[Swag.Macro]
func opensMacro()->u64 { return 5 }
#[Swag.NeedsTrust("it can fail")]
func mayFail()->u64 fail { return 5 }
func safe()->u64 => 5
struct Pool { count: u64 }

impl Pool
{
    #[Swag.NeedsTrust("the count is not tested")]
    mtd cut(count: u64) { .count = count }
    mtd cutAll() { .cut(0) }     // swc-expected-error {{strict_err_untrusted_operation}}
}

interface ICut
{
    #[Swag.NeedsTrust("the count is not tested")]
    mtd cuts(count: u64)
    mtd size()->u64
}

impl ICut for Pool
{
    #[Swag.NeedsTrust("the count is not tested")]
    mtd impl cuts(count: u64) { .count = count }
    mtd impl size()->u64 => .count
}

struct Job { run: func()->u64 }

func direct(d: [..] const u8)->u64 => sums(d.buffer, 1000)                  // swc-expected-error {{strict_err_untrusted_operation}}
func inBlock()->u64 { let x = opens(); return x }                           // swc-expected-error {{strict_err_untrusted_operation}}
func byInline()->u64  => opensInline()                                      // swc-expected-error {{strict_err_untrusted_operation}}
func byGeneric()->u64 => opensAs(5_u64)                                     // swc-expected-error {{strict_err_untrusted_operation}}
func byMacro()->u64 { let x = opensMacro(); return x }                      // swc-expected-error {{strict_err_untrusted_operation}}
func byFail()->u64 { let x = catch mayFail() { return 0 }; return x }       // swc-expected-error {{strict_err_untrusted_operation}}
func byMethod(p: *Pool) { p.cut(9) }                                        // swc-expected-error {{strict_err_untrusted_operation}}
func byWith(p: *Pool) { with p { .cut(9) } }                                // swc-expected-error {{strict_err_untrusted_operation}}
func byInterface(p: ICut) { p.cuts(9) }                                     // swc-expected-error {{strict_err_untrusted_operation}}
func byValue()->u64 { let f = ref opens; return f() }                       // swc-expected-error {{strict_err_untrusted_operation}}
func byTypedValue()->u64 { let f: func()->u64 = ref opens; return f() }     // swc-expected-error {{strict_err_untrusted_operation}}
func byField(j: *Job) { j.run = ref opens }                                 // swc-expected-error {{strict_err_untrusted_operation}}
func byLiteral()->Job          => Job{run: ref opens}                       // swc-expected-error {{strict_err_untrusted_operation}}
func byArgument()->u64         => runs(ref opens)                           // swc-expected-error {{strict_err_untrusted_operation}}
func runs(f: func()->u64)->u64 => f()
func byLambda()->u64           => runs(func() => opens())     // swc-expected-error {{strict_err_untrusted_operation}}
func byClosure()->u64 { let n = 1_u64; let f: func||()->u64 = func|n|()->u64 { return opens() + n }; return f() }     // swc-expected-error {{strict_err_untrusted_operation}}
func takesDefault(count = opens())->u64 => count

// Right: a default value is known when the program is compiled, so that it is a number like another one.
func rightDefault()->u64 => takesDefault()
func byParallel(d: [..] u64)
    where lends d { parallel for |d| i in d.count { d[i] = opens() } }     // swc-expected-error {{strict_err_untrusted_operation}}
func byDefer() { defer { discard opens() } }     // swc-expected-error {{strict_err_untrusted_operation}}

func byNested()->u64
{
    func inner()->u64 => opens()     // swc-expected-error {{strict_err_untrusted_operation}}
    return inner()
}

func byAlias()->u64 { alias other = opens; return other() }     // swc-expected-error {{strict_err_untrusted_operation}}

func right(d: [..] const u8)->u64
{
    #[Swag.Trusted("One is there")]
    { return sums(d.buffer, 1) }
}

#[Swag.Trusted("One is there")]
func rightWhole(d: [..] const u8)->u64 => sums(d.buffer, 1)

func rightValue()->u64
{
    #[Swag.Trusted("Any number is right")]
    { let f = ref opens; return f() }
}

func rightClosure()->u64
{
    #[Swag.Trusted("Any number is right")]
    { return runs(func() => opens()) }
}

func rightInterface(p: ICut)->u64 => p.size()
func rightCast(p: *Pool)->u64 { let i: ICut = p; return i.size() }
func rightSafe()->u64 => runs(ref safe)
