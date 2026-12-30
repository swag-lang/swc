#global #[Swag.StrictSafety]
// Values that `#move` and `#relocate` take away from their variable, and what is used after that.

#test
{
    let source =
        """
            struct Item { x, y: u32 }
            struct Box { item: Item }
            struct Link { value: s32, cursor: maybe *s32 }

            func read()->u32
            {
                var a = Item{1, 2}
                let b = #move a
                return a.y + b.x
            }

            func readRelocated()->u32
            {
                var a = Item{1, 2}
                var b: Item
                b = #relocate a
                return a.x + b.x
            }

            func readInside()->u32
            {
                var a = Item{1, 2}
                let b = Box{#move a}
                return a.x + b.item.x
            }

            func readThrough()->u32
            {
                var a = Item{1, 2}
                let p = ref a.x
                let b = #move a
                return deref p + b.x
            }

            func write()
            {
                var a = Link{value: 1}
                a.cursor = ref a.value
                var b = #move a
                deref unwrap b.cursor = 2
            }

            #main { discard read() + readRelocated() + readInside() + readThrough()
                write() }
            """
    let expected =
        """
            9:16 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            8:19 sanity_note_move_origin: move of 'a' originates here
            17:16 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            16:19 sanity_note_move_origin: move of 'a' originates here
            24:16 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            23:23 sanity_note_move_origin: move of 'a' originates here
            32:20 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            30:13 sema_note_borrow_taken_here: 'p' takes its view here
            31:19 sanity_note_move_origin: move of 'a' originates here
            40:27 sanity_err_write_after_move: cannot write through a pointer into moved-from storage; [help] rebind the pointer before writing through it
            39:19 sanity_note_move_origin: move of 'a' originates here
            """
    expectMessages(source, expected)
}

// A generic function has the message of its source once.
#test
{
    let source =
        """
            struct Pair!{T} { x, y: T }
            func take!{T}(value: T)->T
            {
                var a = Pair!{T}{value, value}
                let b = #move a
                return a.x + b.y
            }

            #main { discard take(1_u32) + cast(u32, take(2_u64)) }
            """
    let expected =
        """
            6:16 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            5:19 sanity_note_move_origin: move of 'a' originates here
            """
    expectMessages(source, expected)
}

// A function that uses what it moved is not run at compile time.
#test
{
    let source =
        """
            struct Item { x: u32 }
            func read()->u32
            {
                var a = Item{1}
                let b = #move a
                return a.x + b.x
            }

            const Bad = #run read()
            #main {}
            """
    let expected =
        """
            6:16 sanity_err_use_after_move: cannot read a moved-from value; [help] assign the value before reading it
            5:19 sanity_note_move_origin: move of 'a' originates here
            """
    expectMessages(source, expected)
}

// What is given a value again, what only one path moves, and what a call can change are not refused.
#test
{
    let source =
        """
            struct Item { x, y: u32 }
            struct Link { value: s32, cursor: maybe *s32 }
            struct Held { x: u32 = 9 }
            impl Held { mtd opDrop() {} }

            func change(item: *Item) { item.x += 1 }
            func half(isMoved: bool)->u32
            {
                var a = Item{3, 4}
                var b = Item{5, 6}
                if isMoved { b = #relocate a }
                return a.x + b.x
            }

            func shift(target, source: *Item) { deref target = #relocate deref source }
            func swap(left, right: *Item)
            {
                let held = #move deref left
                deref left  = #move deref right
                deref right = held
            }

            #main
            {
                var a = Item{1, 2}
                var b = #move a
                a = Item{7, 8}
                Swag.print(a.x + b.y, "|")
                b = #move a
                a.x = 1
                a.y = 2
                change(ref a)
                Swag.print(a.x + a.y + b.x, "|")
                swap(ref a, ref b)
                Swag.print(a.x, b.x, "|")

                for i in 3_u32
                {
                    a = Item{i, i}
                    b = #move a
                }

                a = #relocate b
                b = Item{0, 1}
                a = #relocate a
                shift(ref a, ref a)
                Swag.print(a.x, b.y, "|", half(false), "|")

                var held = Held{3}
                let kept = #move held
                Swag.print(held.x, kept.x, "|")

                var first = Link{value: 5}
                first.cursor = ref first.value
                var next = #move first
                next.cursor       = ref next.value
                deref next.cursor = 6
                let fresh = ref first.value
                deref fresh = 4
                Swag.print(next.value, first.value, "|")

                // A pointer that moves a value can write the next one.
                let place = ref a
                let taken = #move deref place
                deref place = Item{8, 9}
                Swag.print(taken.x, place.y)
            }
            """
    expectOutput(source, "9|11|72|21|8|93|64|29")
}

// The identity of a part of a variable stays in its place.
#test
{
    let source =
        """
            #[Swag.DynCast] struct Base { value: s32 = 1 }
            struct Child { head: s32, using base: Base }
            #main
            {
                var child: Child
                let moved = #move child.base
                child.base = Base{value: 5}
                let base = ref child.base
                Swag.print(moved.value, child.base.value, (catch cast(maybe *Child, base) orelse null) == ref child)
            }
            """
    expectOutput(source, "15true")
}

// With `Lifecycle`, what was moved or dropped holds other bytes.
#test
{
    let source =
        """
            #global #[Swag.Safety(.Lifecycle, true), Swag.Sanity(.Lifecycle, false)]
            struct Small { a, b, c: u8 }
            struct Large { a: [13] u8 }
            struct Held { x: u32 = 9 }
            impl Held { mtd opDrop() {} }
            func shift(target, source: *Large) { deref target = #relocate deref source }

            #main
            {
                var small = Small{1, 2, 3}
                let first = #move small
                Swag.print(small.a == 0xDD and small.b == 0xDD and small.c == 0xDD, first.c, "|")

                var large: Large
                large.a[12] = 5
                var second = #move large
                var count = 0
                for item in large.a { count += item == 0xDD ? 1 : 0 }
                Swag.print(count, second.a[12], "|")
                shift(ref second, ref second)
                Swag.print(second.a[12], "|")

                var held = Held{3}
                Swag.drop(ref held)
                Swag.print(held.x == 0xDDDD_DDDD, "|")
                Swag.init(ref held)
                let kept = #move held
                Swag.print(held.x, kept.x)
            }
            """
    expectOutput(source, "true3|135|5|true|99")
}
