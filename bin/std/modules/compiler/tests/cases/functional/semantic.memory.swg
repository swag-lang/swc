// Ranges of bytes and atomic operations of the language.

// Moves ranges of every size, with every overlap, to compare with a copy made apart.
#test
{
    let source =
        """func check(size, from, target: u64)->bool
           {
               var bytes, wanted: [400] u8
               for i in bytes.count { bytes[i] = cast(u8, (i * 37 + 11) & 0xFF) }
               for i in bytes.count { wanted[i] = bytes[i] }
               for i in size { wanted[target + i] = bytes[from + i] }
               Swag.memmove(ref bytes[target], ref bytes[from], size)
               for i in bytes.count { if bytes[i] != wanted[i] { return false } }
               return true
           }
           func fill(size: u64)->bool
           {
               var bytes: [400] u8
               Swag.memset(ref bytes[3], 0xC5, size)
               for i in bytes.count { if bytes[i] != (i >= 3 and i < 3 + size ? 0xC5_u8 : 0) { return false } }
               return true
           }
           func copy(size: u64)->bool
           {
               var bytes, others: [400] u8
               for i in bytes.count { bytes[i] = cast(u8, i & 0x7F) }
               Swag.memcpy(ref others[5], ref bytes[2], size)
               for i in others.count { if others[i] != (i >= 5 and i < 5 + size ? cast(u8, (i - 3) & 0x7F) : 0) { return false } }
               return true
           }
           #main
           {
               var bad = 0
               for size in [0_u64, 1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 18, 31, 32, 33, 49, 63, 64, 65, 96, 127, 128, 129, 159, 160, 255, 300]
               {
                   for shift in [0_u64, 1, 3, 8, 15, 16, 17, 33, 70]
                   {
                       if not check(size, 5, 5 + shift) { bad += 1 }
                       if not check(size, 5 + shift, 5) { bad += 1 }
                   }
                   if not fill(size) { bad += 1 }
                   if not copy(size) { bad += 1 }
               }
               Swag.print(bad)
           }"""
    expectOutput(source, "0")
}

// Compares ranges that differ at every place, whose sign follows the first difference.
#test
{
    let source =
        """#main
           {
               var bad = 0
               for size in 40_u64
               {
                   var a, b: [48] u8
                   for i in a.count { a[i] = 0x80; b[i] = 0x80 }
                   if Swag.memcmp(ref a[1], ref b[1], size) != 0 { bad += 1 }
                   for at in size
                   {
                       b[1 + at] = 0xFF
                       if at + 1 < size { b[2 + at] = 0 }
                       let first  = Swag.memcmp(ref a[1], ref b[1], size)
                       let second = Swag.memcmp(ref b[1], ref a[1], size)
                       if first >= 0 or second <= 0 { bad += 1 }
                       b[1 + at] = 0x80
                       if at + 1 < size { b[2 + at] = 0x80 }
                   }
               }
               Swag.print(bad)
           }"""
    expectOutput(source, "0")
}

// Gives what was there, for each size and sign, and accepts that nothing reads it.
#test
{
    let source =
        """func run!{T}(first, second: T)
           {
               var a: T = first
               Swag.atomicAdd(ref a, second)
               Swag.print(a == first + #wrap second, " ")
               Swag.print(Swag.atomicExchange(ref a, first) == first + #wrap second, " ")
               Swag.print(Swag.atomicAnd(ref a, second) == first, a == first & second, " ")
               Swag.print(Swag.atomicOr(ref a, first) == first & second, a == first, " ")
               Swag.print(Swag.atomicXor(ref a, second) == first, a == first ^ second, " ")
               Swag.print(Swag.atomicCompareExchange(ref a, first, second) == first ^ second, a == first ^ second, " ")
               Swag.print(Swag.atomicCompareExchange(ref a, first ^ second, second) == first ^ second, a == second, " ")
               Swag.atomicStore(ref a, first)
               Swag.print(Swag.atomicLoad(ref a) == first, "/")
           }
           #main
           {
               run!{u8}(0xF3, 0x35)
               run!{s8}(-100, -90)
               run!{u16}(0xFFF0, 0x1234)
               run!{s16}(-30000, -30000)
               run!{u32}(0xFFFF_FFF0, 0x1234_5678)
               run!{s32}(-5, 7)
               run!{u64}(0xFFFF_FFFF_FFFF_FFF0, 0x1234_5678_9ABC_DEF0)
               run!{s64}(-5, 7)
               var number = 5
               Swag.prefetch(ref number)
               Swag.prefetch(null)
           }"""
    const Line = "true true truetrue truetrue truetrue truetrue truetrue true/"
    var expected: String
    for 8
    {
        expected += Line
    }

    expectOutput(source, expected)
}

// Refuses what cannot be changed.
#test
{
    let source =
        """#main
           {
               let a = 1
               discard Swag.atomicAdd(ref a, 1)
           }"""
    let expected =
        """4:18 sema_err_no_overload_match: no overload of 'Swag.atomicAdd' accepts the supplied arguments
4:18 sema_note_operand_has_type: operand has type '*const s32'"""
    expectMessages(source, expected)
}

// An address without a type can be the one of a slice.
#test
{
    let source =
        """#[Swag.NoInline]
           func sizeOf(address: maybe *const void)->u64
           {
               let view = cast(maybe [..] const u8, address)
               return view == null ? 99 : view.count
           }
           #main { let a = [1_u8, 2, 3]; let s: [..] const u8 = a; Swag.print(sizeOf(ref s)) }"""
    expectOutput(source, "3")
}

// The fields of a struct received by value, and what they show, are only read.
#test
{
    let source =
        """struct Item
           {
               v: s32
           }
           struct Group
           {
               y: [..] s32
               p: *Item
           }
           func write(group: Group)
           {
               group.y[0] = 5
               group.p.v = 5
           }
           func allowed(group: Group, slice: [..] s32, item: *Item, shown: *const Group)
           {
               slice[0] = 1
               item.v = 1
               shown.y[0] = 1
               let copy = group
               copy.y[0] = 1
               deref group.p = Item{2}
           }
           #main
           {
               var a: [1] s32
               var item: Item
               var group = Group{a, ref item}
               write(group)
               allowed(group, a, ref item, ref group)
           }"""
    let expected =
        """12:5 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
           13:5 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

// Nothing names the storage of an array literal, so a slice of it is read-only.
#test
{
    let source =
        """func write(items: [..] s32)
           {
               items[0] = 5
           }
           #main
           {
               var x = 3
               let read: [..] const s32 = [x, 2]
               var kept = [x, 2]
               write(kept)
               write([x, read[0]])
           }"""
    let expected =
        """11:11 sema_err_cannot_cast_const: cannot cast from '[2] s32' to '[..] s32', because it would remove the 'const' qualifier"""
    expectMessages(source, expected)
}

// `with` opens no way to write what a struct received by value shows.
#test
{
    let source =
        """struct Item
           {
               v: s32
           }
           struct Group
           {
               y: [..] s32
               p: *Item
           }
           func write(group: Group)
           {
               with group
               {
                   .y[0] = 5
               }

               with group.p
               {
                   .v = 5
               }
           }
           func allowed(group: *Group)
           {
               with group.p
               {
                   .v = 5
               }
           }
           #main
           {
               var a: [1] s32
               var item: Item
               var group = Group{a, ref item}
               write(group)
               allowed(ref group)
           }"""
    let expected =
        """14:9 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value
           19:9 sema_err_assign_to_const: cannot modify read-only parameter 'group' through this expression; [help] copy it to a local 'var', or accept a pointer to mutate the caller's value"""
    expectMessages(source, expected)
}

// A struct without a field has a place too.
#test
{
    let source =
        """struct E {}
           struct F { a: E; b: s32 }
           #main { Swag.print(#sizeof(E), " ", #sizeof(F), " ", #offsetof(F.b), " ", #sizeof([3] E), "\\n") }"""
    expectOutput(source, "1 8 4 3\n")
}

#test
{
    // A pointer to one value can give a slice, which has the count that the range tells.
    let source =
        """struct Pair { a: s32 }
           #main { var list = [10, 20, 30]
            let p = ref list[1]
            let s = p[0 to 1]
            #assert(#typeof(s) == #type [..] s32)
            s[0] = 5
            var pairs: [2] Pair = [{1}, {2}]
            let q = ref pairs[0]
            Swag.print(list[1], " ", s.count, " ", s[1], " ", q[1 until 2][0].a) }"""
    expectOutput(source, "5 2 30 2")
}

#test
{
    // The slice keeps whether the value can change, and its range can start at the pointer.
    let source =
        """#main { var arr = [10, 20, 30, 40]
            let p = ref arr[2]; Swag.print(#typeof(p), " ", #typeof(ref arr[1]), " ", #typeof(p[0 to 1])) }"""
    expectOutput(source, "*s32 *s32 [..] s32")
}

#test
{
    let source =
        """#main { let arr = [10, 20, 30, 40]
            let p = ref arr[2]; let q = p[0 until 2]; Swag.print(q.count, #typeof(q)) }"""
    expectOutput(source, "2[..] const s32")
}

#test
{
    let source =
        """#main { let arr = [10, 20, 30, 40]
            let p = ref arr[2]; let q = p[to 2]; Swag.print(q.count, #typeof(q)) }"""
    expectOutput(source, "3[..] const s32")
}
