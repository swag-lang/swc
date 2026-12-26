#global #[Swag.StrictSafety]
#global private
using Core

// An error in an instance whose argument is a record without a name, with a structure or an address inside.

struct Thing
{
    count: u64
}

func reads!{T}(value: *const T)->u64
{
    var list: Array!{T}
    list.add(deref value)
    let first = ref list[0]
    list.clear()
    let number = cast(u64, first)     // swc-expected-error {{strict_err_ended_view}}
    return number + #sizeof(T)        // swc-expected-error {{strict_err_ended_view}}
}

func readsPair!{K, V}(key: K, value: V)->u64
{
    let pair = {key: key, value: value}
    return reads(ref pair)
}

func calls()->u64
{
    var thing: Thing
    return readsPair!{u32, maybe *Thing}(1, ref thing) + readsPair!{u32, Thing}(1, thing)
}

// Right: nothing reads the element once the list is empty.
func counts!{T}(value: *const T)->u64
{
    var list: Array!{T}
    list.add(deref value)
    let count = list.count
    list.clear()
    return count
}

func callsRight()->u64
{
    var thing: Thing
    let pair = {key: 1_u32, value: ref thing}
    return counts(ref pair)
}

// More fields of records than the program has structures: a record names its fields by their number, and not a structure.
func makesRecords()
{
    discard {r0n0: 0_u8, r0n1: 1_u8, r0n2: 2_u8, r0n3: 3_u8, r0n4: 4_u8, r0n5: 5_u8, r0n6: 6_u8, r0n7: 7_u8, r0n8: 8_u8, r0n9: 9_u8, r0n10: 10_u8, r0n11: 11_u8}
    discard {r1n0: 0_u8, r1n1: 1_u8, r1n2: 2_u8, r1n3: 3_u8, r1n4: 4_u8, r1n5: 5_u8, r1n6: 6_u8, r1n7: 7_u8, r1n8: 8_u8, r1n9: 9_u8, r1n10: 10_u8, r1n11: 11_u8}
    discard {r2n0: 0_u8, r2n1: 1_u8, r2n2: 2_u8, r2n3: 3_u8, r2n4: 4_u8, r2n5: 5_u8, r2n6: 6_u8, r2n7: 7_u8, r2n8: 8_u8, r2n9: 9_u8, r2n10: 10_u8, r2n11: 11_u8}
    discard {r3n0: 0_u8, r3n1: 1_u8, r3n2: 2_u8, r3n3: 3_u8, r3n4: 4_u8, r3n5: 5_u8, r3n6: 6_u8, r3n7: 7_u8, r3n8: 8_u8, r3n9: 9_u8, r3n10: 10_u8, r3n11: 11_u8}
    discard {r4n0: 0_u8, r4n1: 1_u8, r4n2: 2_u8, r4n3: 3_u8, r4n4: 4_u8, r4n5: 5_u8, r4n6: 6_u8, r4n7: 7_u8, r4n8: 8_u8, r4n9: 9_u8, r4n10: 10_u8, r4n11: 11_u8}
    discard {r5n0: 0_u8, r5n1: 1_u8, r5n2: 2_u8, r5n3: 3_u8, r5n4: 4_u8, r5n5: 5_u8, r5n6: 6_u8, r5n7: 7_u8, r5n8: 8_u8, r5n9: 9_u8, r5n10: 10_u8, r5n11: 11_u8}
    discard {r6n0: 0_u8, r6n1: 1_u8, r6n2: 2_u8, r6n3: 3_u8, r6n4: 4_u8, r6n5: 5_u8, r6n6: 6_u8, r6n7: 7_u8, r6n8: 8_u8, r6n9: 9_u8, r6n10: 10_u8, r6n11: 11_u8}
    discard {r7n0: 0_u8, r7n1: 1_u8, r7n2: 2_u8, r7n3: 3_u8, r7n4: 4_u8, r7n5: 5_u8, r7n6: 6_u8, r7n7: 7_u8, r7n8: 8_u8, r7n9: 9_u8, r7n10: 10_u8, r7n11: 11_u8}
    discard {r8n0: 0_u8, r8n1: 1_u8, r8n2: 2_u8, r8n3: 3_u8, r8n4: 4_u8, r8n5: 5_u8, r8n6: 6_u8, r8n7: 7_u8, r8n8: 8_u8, r8n9: 9_u8, r8n10: 10_u8, r8n11: 11_u8}
    discard {r9n0: 0_u8, r9n1: 1_u8, r9n2: 2_u8, r9n3: 3_u8, r9n4: 4_u8, r9n5: 5_u8, r9n6: 6_u8, r9n7: 7_u8, r9n8: 8_u8, r9n9: 9_u8, r9n10: 10_u8, r9n11: 11_u8}
    discard {r10n0: 0_u8, r10n1: 1_u8, r10n2: 2_u8, r10n3: 3_u8, r10n4: 4_u8, r10n5: 5_u8, r10n6: 6_u8, r10n7: 7_u8, r10n8: 8_u8, r10n9: 9_u8, r10n10: 10_u8, r10n11: 11_u8}
    discard {r11n0: 0_u8, r11n1: 1_u8, r11n2: 2_u8, r11n3: 3_u8, r11n4: 4_u8, r11n5: 5_u8, r11n6: 6_u8, r11n7: 7_u8, r11n8: 8_u8, r11n9: 9_u8, r11n10: 10_u8, r11n11: 11_u8}
}
