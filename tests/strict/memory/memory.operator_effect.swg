#global #[Swag.StrictSafety]
#global private
using Core
// A list behind an operator, whose function is generic: what it ends and what it keeps is known.

struct SigArray!{T} { callbacks: Array!{T} }
impl SigArray
{
    mtd add(fn: T) { .callbacks.add(fn); }
    mtd opAssign!{op: Swag.Operator}(fn: T) { .callbacks.clear(); .add(fn); }
    mtd wipe!{op: Swag.Operator}(fn: T) { .callbacks.clear(); .add(fn); }
}
struct Btn!{T} { sig: SigArray!{T}, n: u32 }
func one(b: *Btn!{u32}) { let v = ref b.sig.callbacks[0]; b.sig += 3; deref v = 1; }     // swc-expected-error {{strict_err_ended_view}}
func two(b: *Btn!{u32}) { let v = ref b.sig.callbacks[0]; b.sig.wipe!{.AddAssign}(3); deref v = 1; }                           // swc-expected-error {{strict_err_ended_view}}
func three(b: *Btn!{string}) { let v = ref b.sig.callbacks[0]; b.sig += "a"; deref v = "b"; }                                  // swc-expected-error {{strict_err_ended_view}}
func four(b: *Btn!{string}, name: *String) { b.sig.add(name.toString()); name.clear(); discard b.sig.callbacks[0].count; }     // swc-expected-error {{strict_err_ended_view}}
func five(b: *Btn!{string}, name: *String) { b.sig += name.toString(); name.clear(); discard b.sig.callbacks[0].count; }       // swc-expected-error {{strict_err_ended_view}}
