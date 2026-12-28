#global #[Swag.StrictSafety]
#global private

using Core

// Two structures with the same types at the same places convert to each other, but not to write what the target keeps for itself.
struct Pair { count: u64, other: u64 }
func converts(s: KeptSame)->KeptHead => cast(KeptHead, s)     // swc-expected-error {{sema_err_struct_cast_field_access}}
func convertsPointed(s: *const KeptSame)->KeptHead { let h: KeptHead = cast(KeptHead, deref s)     // swc-expected-error {{sema_err_struct_cast_field_access}}
    return h }
func convertsRecord()->KeptHead { let t = {count: 9_u64, items: [1_u8, 2, 3, 4], other: 1_u64}
    return cast(KeptHead, t) }     // swc-expected-error {{sema_err_struct_cast_field_access}}
func makes()->KeptHead { let t: KeptSame = {count: 9}
    return KeptHead{other: t.other} }
func convertsToPrivate(s: Pair)->KeptHidden => cast(KeptHidden, s)                  // swc-expected-error {{sema_err_struct_cast_field_access}}
func convertsToPlace(s: KeptSame)->KeptHead { var h: KeptHead
    deref (ref h) = cast(KeptHead, s)     // swc-expected-error {{sema_err_struct_cast_field_access}}
    return h }
func convertsSilently(s: KeptSame)->KeptHead { let h: KeptHead = s     // swc-expected-error {{sema_err_cannot_cast}}
    return h }
func convertsInPlace(s: *KeptHidden, x: Pair) { deref s = cast(KeptHidden, x) }     // swc-expected-error {{sema_err_struct_cast_field_access}}
func convertsArray(s: [2] KeptSame)->[2] KeptHead => cast([2] KeptHead, s)          // swc-expected-error {{sema_err_array_cast_requires_const_folding}}
func convertsSlice(s: [..] KeptSame)->[..] KeptHead
    where result from s => cast([..] KeptHead, s)     // swc-expected-error {{strict_err_untrusted_operation}}
