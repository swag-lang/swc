#global #[Swag.StrictSafety]
#global private

using Core

// A constant, a variable of the program, a field and a parameter have no code around their value, so nothing there answers for a dangerous call.
#[Swag.NeedsTrust("the number is not written")]
func opens()->u64 => 5
struct Job { run: func()->u64 = ref opens }     // swc-expected-error {{strict_err_untrusted_operation}}
var g_Run: func()->u64 = ref opens              // swc-expected-error {{strict_err_untrusted_operation}}
const Run: func()->u64 = ref opens              // swc-expected-error {{strict_err_untrusted_operation}}
const Runs = [ref opens, ref opens]             // swc-expected-error {{strict_err_untrusted_operation}}
func byDefault(f: func()->u64 = ref opens)->u64 => f()     // swc-expected-error {{strict_err_untrusted_operation}}
func b()->u64 => Run()
func c()->u64 => Runs[1]()
func d()->u64 => byDefault()
const Number = opens()
func e()->u64 => Number
#[Swag.Foreign("libc.so.6")]
func getPlain()->s32
struct Job2 { run: func()->s32 = ref getPlain }     // swc-expected-error {{strict_err_untrusted_operation}}
var g_Run2: func()->s32 = ref getPlain     // swc-expected-error {{strict_err_untrusted_operation}}
