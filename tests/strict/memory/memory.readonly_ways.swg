#global #[Swag.StrictSafety]
#global private

using Core

// A 'readonly' field is only written by the source of its type, whatever the way to it.

func assigns(h: *KeptHead) { h.count = 9 }                              // swc-expected-error {{sema_err_field_readonly}}
func adds(h: *KeptHead) { h.count += 9 }                                // swc-expected-error {{sema_err_field_readonly}}
func element(h: *KeptHead) { h.items[1] = 9 }                           // swc-expected-error {{sema_err_assign_to_const}}
func byRef(h: *KeptHead) { let p: *u64 = ref h.count     // swc-expected-error {{sema_err_cannot_cast_const}}
    deref p = 9 }
func bySlice(h: *KeptHead) { let p: [..] u8 = h.items     // swc-expected-error {{sema_err_cannot_cast_const}}
    p[0] = 9 }
func literal()->KeptHead => KeptHead{count: 9, items: [1, 2, 3, 4], other: 1}     // swc-expected-error {{sema_err_struct_cast_field_access}} {{sema_err_struct_cast_field_access}}
func literalByPlace()->KeptHead => {9, [1, 2, 3, 4], 1}                 // swc-expected-error {{sema_err_struct_cast_field_access}} {{sema_err_struct_cast_field_access}}
func byCast(s: KeptSame)->KeptHead => cast(KeptHead, s)                 // swc-expected-error {{sema_err_struct_cast_field_access}}
func byUsing(h: *KeptHolder) { h.count = 9 }                            // swc-expected-error {{sema_err_field_readonly}}
func byField(h: *KeptHolder) { h.head.count = 9 }                       // swc-expected-error {{sema_err_field_readonly}}
func inArray(h: *[2] KeptHead) { (deref h)[1].count = 9 }               // swc-expected-error {{sema_err_field_readonly}}
func inGeneric(h: *Gen!{u8}) { h.count = 9 }                            // swc-expected-error {{sema_err_field_readonly}}
func inWith(h: *KeptHead) { with h { .count = 9 } }                     // swc-expected-error {{sema_err_assign_to_const}}

func inLoop(h: *[2] KeptHead)
{
    for ref x in deref h
    {
        x.count = 9     // swc-expected-error {{sema_err_field_readonly}}
    }
}
func bySet(h: *KeptHead) { Memory.set(h, 9, #sizeof(KeptHead)) }             // swc-expected-error {{strict_err_untrusted_operation}}
func byField2(h: *KeptHead) { Memory.set(ref h.count, 9, 8) }                // swc-expected-error {{sema_err_cannot_cast_const}}
func bySwap(h: *KeptHead, x: *u64) { swaps(ref h.count, x) }                 // swc-expected-error {{sema_err_cannot_cast_const}}
func byBytes(h: *KeptHead) { let bytes = cast([*] u8, h)
    bytes[0] = 9 }     // swc-expected-error {{strict_err_untrusted_operation}}

func whole(h: *KeptHead, from: *const KeptHead) { deref h = deref from }
func reads(h: *KeptHead)->u64 => h.count + h.items[0] + h.other
func calls(h: *KeptHead) { h.grow()
    h.other = 1 }
func made()->KeptHead => {}
func makes()->KeptHead => {other: 5}
func swaps(a, b: *u64) { let x = deref a
    deref a = deref b
    deref b = x }
func byMoved(h: *KeptHead, x: *u64) { deref (ref h.count) = #move deref x }           // swc-expected-error {{sema_err_assign_to_const}}
func byCastRef(h: *KeptHead) { let p = cast(*u64, h)     // swc-expected-error {{strict_err_untrusted_operation}}
    deref p = 9 }
func byClosure(h: *KeptHead) { let f: func||() = func|h|() { h.count = 9 }     // swc-expected-error {{sema_err_field_readonly}}
    f() }
func byOut(h: *KeptHead) { fills(ref h.count) }     // swc-expected-error {{sema_err_cannot_cast_const}}
func fills(a: *u64) { deref a = 9 }
func byAny(h: *KeptHead) { let a: any = ref h.count     // swc-expected-error {{sema_err_cannot_cast_const}}
    fillsAny(a) }
func fillsAny(a: any) { discard a }
