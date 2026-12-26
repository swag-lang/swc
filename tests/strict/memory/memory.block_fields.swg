#global #[Swag.StrictSafety]
#global private

using Core

// The trusted functions of a type with a block believe the numbers beside it. Strict code writes them, the address and the interface that releases
// it only in the source of the type.
struct Both { using bag: KeptBag; more: u64 }

struct Plain
{
    #[Swag.View]
    data: [*] u8; count: u64
}

func setsCount(b: *KeptBag) { b.count = 9 }                                    // swc-expected-error {{strict_err_untrusted_operation}}
func setsBlock(b: *KeptBag) { b.data = b.data + 1000 }                         // swc-expected-error {{strict_err_untrusted_operation}}
func setsByPointer(b: *KeptBag) { let p: *u64 = ref b.count; deref p = 9 }     // swc-expected-error {{sema_err_cannot_cast_const}}
func makes(p: [*] u8)->KeptBag => KeptBag{data: p, count: 9}                   // swc-expected-error {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}}
func makesByPlace(p: [*] u8)->KeptBag => {p, 9, String.from("a"), false}       // swc-expected-error {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}}
func converts(p: *Plain)->KeptBlock => cast(KeptBlock, deref p)                // swc-expected-error {{strict_err_untrusted_operation}}
func setsByUsing(b: *Both) { b.count = 9 }                                     // swc-expected-error {{sema_err_field_readonly}}

func setsInLoop(b: *[2] KeptBag)
{
    for ref x in deref b
    {
        x.count = 9     // swc-expected-error {{strict_err_untrusted_operation}}
    }
}
func setsByWith(b: *KeptBag) { with b { .count = 9 } }     // swc-expected-error {{sema_err_assign_to_const}}
func setsCountOfList(l: *Array!{u8}) { l.count = 9 }       // swc-expected-error {{strict_err_untrusted_operation}}
func setsLengthOfText(l: *String) { l.length = 9 }         // swc-expected-error {{strict_err_untrusted_operation}}
func shortens(l: *Array!{u8}) { l.count -= 1 }             // swc-expected-error {{strict_err_untrusted_operation}}
func convertsRecord(p: [*] u8)->KeptBlock { let t = {data: p, count: 9_u64}; return cast(KeptBlock, t) }     // swc-expected-error {{strict_err_untrusted_operation}}
func setsInClosure(b: *KeptBag) { let f: func||() = func|b|() { b.count = 9 }; f() }     // swc-expected-error {{strict_err_untrusted_operation}}

func reads(b: *KeptBag)->u64 => b.count
func callsMethod(b: *KeptBag) { b.flag = true; b.shrink() }
func setsOtherField(b: *KeptBag) { b.name = String.from("a") }
func setsOwnType(p: *Plain) { p.count = 9 }

func setsInBlock(b: *KeptBag)
{
    #[Swag.Trusted("The block has more")]
    { b.count = 9 }
}

#[Swag.Trusted("The block has more")]
func setsInTrusted(b: *KeptBag) { b.count = 9 }

func setsInTrustedClosure(b: *KeptBag)
{
    #[Swag.Trusted("The block has more")]
    { let f: func||() = func|b|() { b.count = 9 }; f() }
}

func changesList(l: *Array!{u8})->u64
    where ends l { l.clear(); l.add(1); return l.count + l.capacity }
