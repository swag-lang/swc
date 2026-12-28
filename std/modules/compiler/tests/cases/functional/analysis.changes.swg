using Core

// Views that are read after their storage was moved, released or given to another value.

// Expects each error of `body` to be `ids`, in the order of the source, on a line that ends with `//!`.
//
// `body` can use a list that owns its elements. `guardsValues` adds the checks of the values that a call holds.
private func expectChanges(body: string, ids: [..] const DiagnosticId, guardsValues = false, caller = #callerlocation)
{
    let source = Format.toString("""
        #global private
        struct List { data: maybe [*] s32, count: u64, room: u64 }
        impl List
        {
        mtd opDrop() { .release(.data, .room) }
        #[Swag.NoInline]
        mtd release(data: maybe [*] s32, room: u64)
        {
        var request: Swag.AllocatorRequest
        request.address = data
        request.size    = room * 4
        if data { (unwrap Swag.getContext().allocator).free(ref request) }
        }
        mtd reset() { .release(.data, .room)
            .data = null
            .count, .room = 0 }
        mtd add(value: s32)
        {
        if .count == .room
        {
        var request: Swag.AllocatorRequest
        request.address = .data
        request.oldSize = .room * 4
        request.size    = .room * 8 + 16
        (unwrap Swag.getContext().allocator).realloc(ref request)
        .data = cast([*] s32, unwrap request.address)
        .room = .room * 2 + 4
        }
        (unwrap .data)[.count] = value
        .count += 1
        }
        mtd set(index: u64, value: s32) { (unwrap .data)[index] = value }
        mtd slice()->[..] s32 => Swag.makeSlice(unwrap .data, .count)
        mtd const view()->[..] const s32 => Swag.makeSlice(unwrap .data, .count)
        #[Swag.Macro]
        mtd opVisit!{ptr: bool}(stmt: #code(item, index: u64))
        {
        for turn in .count { #inject(stmt, item = (unwrap .data)[turn], index = turn) }
        }
        }
        #[Swag.NoInline]
        func keep(v: s32)->s32 => v
        struct Pair { first, second: List, other: maybe *List }
        %
        """, body)
    var file   = SourceFile.fromText("t.swg", source.toString())
    var unit: SyntaxUnit
    unit.parse(ref file)
    let program = lowerSources([LoweringSource{ref file, ref unit}], {safety: {borrows: guardsValues}})
    var count: u64
    for ref item in unit.diagnostics.items where item.severity == .Error
    {
        let text = file.text()
        var end  = cast(u64, item.start)
        while end < text.count and text[end] != '\n'
        {
            end += 1
        }

        Swag.require(count < ids.count and item.id == ids[count] and text[end - 1] == '!', item.message.toString(), caller)
        count += 1
    }

    Swag.require(count == ids.count and program.errorCount == ids.count, "a message is missing", caller)
}

#test
{
    expectChanges("""
        #main { var list: List     //!
            list.add(1)     //!
            let view = list.view()     //!
            list.add(2)     //!
            discard keep(view[0]) }     //!
        """, [.SanityErrBorrowInvalidated])
    expectChanges("""
        func last(list: *List)->s32 { let view = list.view()     //!
            list.reset()     //!
            return view[0] }     //!
        #main { var list: List
            discard last(ref list) }
        """, [.SanityErrBorrowInvalidated])

    // Through a field, a method of a method, and a loop.
    expectChanges("""
        impl Pair { mtd refill() { .first.reset()
            .first.add(1) } }
        #main { var pair: Pair     //!
            pair.first.add(1)     //!
            let view = pair.first.view()     //!
            pair.refill()     //!
            discard keep(view[0]) }     //!
        """, [.SanityErrBorrowInvalidated])
    expectChanges("""
        #main { var list: List     //!
            list.add(1)     //!
            let view = list.view()     //!
            for i in 3 { discard keep(view[0])     //!
            list.add(cast(s32, i)) } }     //!
        """, [.SanityErrBorrowInvalidated])
    expectChanges("""
        func sum(list: *List)->s32
        {
        var total: s32
        for item in list.view() { total += item }
        for ref item in list.slice()
        {
        list.add(1)     //!
        total += deref item
        }
        return total
        }
        #main { var list: List
            discard keep(sum(ref list)) }
        """, [.SanityErrBorrowInvalidated])
}

// What is right near them.
#test
{
    // The view is read before, taken again, or shows something else.
    expectChanges("""
        #main { var list: List
            list.add(1)
            let view = list.view()
            discard keep(view[0])
            list.add(2) }
        """, [])
    expectChanges("""
        #main { var list: List
            list.add(1)
            var view = list.view()
            list.add(2)
            view = list.view()
            discard keep(view[0]) }
        """, [])
    expectChanges("""
        #main { var pair: Pair
            pair.first.add(1)
            let view = pair.first.view()
            pair.second.add(2)
            discard keep(view[0]) }
        """, [])
    expectChanges("""
        #main { var list: List
            list.add(1)
            let view = list.view()
            list.set(0, 2)
            discard keep(view[0]) }
        """, [])

    // Only one of the values that a call returns together shows the list.
    expectChanges("""
        #[Swag.NoInline]
        func resolve(list: *List, path: string)->struct {parent: *s32, name: string} => {ref list.slice()[0], path}
        #main { var list: List
            list.add(1)
            let {parent, name} = resolve(ref list, "ab")
            discard keep(deref parent)
            list.add(2)
            discard keep(cast(s32, name.count)) }
        """, [])
    expectChanges("""
        #[Swag.NoInline]
        func resolve(list: *List, path: string)->struct {parent: *s32, name: string} => {ref list.slice()[0], path}
        #main { var list: List     //!
            list.add(1)     //!
            let {parent, name} = resolve(ref list, "ab")     //!
            discard keep(cast(s32, name.count))     //!
            list.add(2)     //!
            discard keep(deref parent) }     //!
        """, [.SanityErrBorrowInvalidated])

    // The list was moved away with what it held.
    expectChanges("""
        func refill(list: *List)->s32
        {
        let old = #move deref list
        var total: s32
        for ref item in old.view() { list.add(deref item)
            total += deref item }
        return total
        }
        #main { var list: List
            list.add(1)
            discard keep(refill(ref list)) }
        """, [])

    // The method changes what its receiver only points to.
    expectChanges("""
        impl Pair { mtd change() { if .other { .other.add(1) } } }
        #main { var pair: Pair
            pair.first.add(1)
            let view = pair.first.view()
            pair.change()
            discard keep(view[0]) }
        """, [])

    // The view is null where the list changes.
    expectChanges("""
        func test(list: *List, isThere: bool)->s32
        {
        var item: maybe *s32
        if isThere { item = ref list.slice()[0] }
        if item == null { list.add(1) }
        return item == null ? 0 : deref item
        }
        #main { var list: List
            discard keep(test(ref list, false)) }
        """, [])
}

// The check that a build adds before a write receives the address of the variable, and reads nothing.
#test
{
    expectChanges("""
        struct Shown { items: [..] const s32, count: s32 }
        #[Swag.NoInline]
        func total(shown: Shown)->s32 => shown.count
        func work(list: *List)->s32
        {
        var shown = Shown{items: list.view()}
        discard total(shown)
        list.add(1)
        shown.items = list.view()
        return total(shown)
        }
        #main { var list: List
            discard work(ref list) }
        """, [], guardsValues: true)
}

// A list that changes while a loop visits it.
#test
{
    expectChanges("""
        #main { var list: List     //!
            list.add(1)     //!
            for item in list { list.add(item) } }     //!
        """, [.SanityErrCollectionMutated])
    expectChanges("""
        #main { var list: List     //!
            for item in list { if item == 1 { list.reset()     //!
            continue } } }     //!
        """, [.SanityErrCollectionMutated])
    expectChanges("""
        #main { var list: List
            for item in list { if item == 1 { list.reset()
            break } } }
        """, [])
    expectChanges("""
        #main { var list: List
            for item in list { for _ in 2 { list.add(item) }
            return
        } }
        """, [])

    // The cleanup of what can fail calls others after the method.
    expectChanges("""
        impl List { mtd grow() fail { if .count > 5 { fail 1 }
            .add(1) } }
        func fill(list: *List) fail { var other: List     //!
            defer other.add(1)     //!
            for item in list { discard keep(item)     //!
            try list.grow() } }     //!
        #main { var list: List
            catch fill(ref list) }
        """, [.SanityErrCollectionMutated])

    // One that gives a view, or that changes an element, keeps the structure.
    expectChanges("""
        #main { var list: List
            for item in list { list.set(0, item)
            discard keep(list.slice()[0]) } }
        """, [])
    expectChanges("""
        #main { var pair: Pair
            for item in pair.first { pair.second.add(item) } }
        """, [])
}

// The payload of a tagged union ends with its case, also in code that `if false` never runs.
#test
{
    expectChanges("""
        enum Kind { Dot, Box }
        struct Shape
        {
        using form: union(Kind)
        {
        case .Dot: dot: struct{ x: s32 }
        case .Box: box: struct{ w, h: s32 }
        } = .Dot{x: 1}
        }
        #main { var shape: Shape     //!
            shape.form = .Dot{x: 1}     //!
            let view = ref shape.dot     //!
            shape.form = .Box{w: 1, h: 2}     //!
            discard keep(view.x) }     //!
        """, [.SanityErrBorrowInvalidated])
    expectChanges("""
        #main { if false { var list: List     //!
            let view = list.view()     //!
            list.add(1)     //!
            discard keep(view[0]) } }     //!
        """, [.SanityErrBorrowInvalidated])
}

// What a function creates leads to what it was given, and its caller cannot return it.
#test
{
    expectChanges("""
        struct Box { target: maybe *s32 }
        #[Swag.NoInline]
        func create(target: *s32)->*Box
        {
        var request: Swag.AllocatorRequest
        request.size = #sizeof(Box)
        (unwrap Swag.getContext().allocator).alloc(ref request)
        let box = cast(*Box, unwrap request.address)
        box.target = target
        return box
        }
        func give()->*Box { var v = 1     //!
            return create(ref v) }     //!
        func pass(v: *s32)->*Box => create(v)
        #main { var v = 1
            discard give()
            discard pass(ref v) }
        """, [.SanityErrBorrowEscape])
}
