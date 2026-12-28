#global #[Swag.StrictSafety]
#global private

using Core

// The trusted functions of a type with a block believe the numbers beside it. Strict code writes them, the address and the interface that releases
// it only in the source of the type.
struct Both { using bag: KeptBag, more: u64 }

struct Plain
{
    #[Swag.View]
    data: [*] u8, count: u64
}

func setsCount(b: *KeptBag) { b.count = 9 }                                    // swc-expected-error {{strict_err_untrusted_operation}}
func setsBlock(b: *KeptBag) { b.data = b.data + 1000 }                         // swc-expected-error {{strict_err_untrusted_operation}}
func setsByPointer(b: *KeptBag) { let p: *u64 = ref b.count     // swc-expected-error {{sema_err_cannot_cast_const}}
    deref p = 9 }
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
func convertsRecord(p: [*] u8)->KeptBlock { let t = {data: p, count: 9_u64}
    return cast(KeptBlock, t) }     // swc-expected-error {{strict_err_untrusted_operation}}
func setsInClosure(b: *KeptBag) { let f: func||() = func|b|() { b.count = 9 }     // swc-expected-error {{strict_err_untrusted_operation}}
    f() }

func reads(b: *KeptBag)->u64 => b.count
func callsMethod(b: *KeptBag) { b.flag = true
    b.shrink() }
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
    { let f: func||() = func|b|() { b.count = 9 }
        f() }
}

func changesList(l: *Array!{u8})->u64
    where ends l { l.clear()
        l.add(1)
        return l.count + l.capacity }

// The numbers of a structure, of an array or of a lent field go with the block too, and each field of a union has the bytes of the address.
func setsPart(p: *KeptParts) { p.span.count = 9 }                 // swc-expected-error {{sema_err_assign_to_const}}
func setsWholePart(p: *KeptParts) { p.span = KeptSpan{9, 9} }     // swc-expected-error {{strict_err_untrusted_operation}}
func setsInArray(p: *KeptParts) { p.sizes[0] = 9 }                // swc-expected-error {{sema_err_assign_to_const}}
func setsInRecord(p: *KeptParts) { p.pair.last = 9 }              // swc-expected-error {{sema_err_assign_to_const}}
func setsRecord(p: *KeptParts) { p.pair = {1, 9} }                // swc-expected-error {{strict_err_untrusted_operation}}
func setsLent(p: *KeptParts) { p.count = 9 }                      // swc-expected-error {{sema_err_assign_to_const}}
func setsBesideUnion(p: *KeptOver) { p.count = 9 }                // swc-expected-error {{strict_err_untrusted_operation}}
func setsHalfOfAddress(p: *KeptOver) { p.half[0] = 9 }            // swc-expected-error {{sema_err_assign_to_const}}
func setsAddressAsFloat(p: *KeptRaw) { p.real = 9 }               // swc-expected-error {{strict_err_untrusted_operation}}

func setsRatio(p: *KeptParts) { p.ratio = 9 }
func setsName(p: *KeptOver) { p.name = "a" }
func setsSpan(p: *KeptSpan) { p.count = 9 }
func readsParts(p: *KeptParts)->u64 => p.span.count + p.sizes[1] + p.size

func makesFalseList(p: [*] u8)->u64
{
    let list = Array!{u8}{buffer: p, count: 9}     // swc-expected-error {{strict_err_untrusted_operation}} {{strict_err_untrusted_operation}}
    return list.count
}
