#global #[Swag.StrictSafety]
using Core

// Views that leave a function through a call that is not known, a cast to a type known at run time, or a failed check,
// and what is reported beside them.

// Expects each message of `source` to be `ids`, in the order of their places. The notes come after them, in `notes`.
private func expectViews(source: string, ids: [..] const DiagnosticId, notes: [..] const DiagnosticId = [], caller = #callerlocation)
{
    var file = SourceFile.fromText("t.swg", source)
    var unit: SyntaxUnit
    unit.parse(ref file)
    discard lowerSources([LoweringSource{ref file, ref unit}])
    var errors, others: u64
    for ref item in unit.diagnostics.items
    {
        if item.severity == .Error
        {
            Swag.require(errors < ids.count and item.id == ids[errors], item.message.toString(), caller)
            errors += 1
        }
        else if notes.count != 0
        {
            Swag.require(others < notes.count and item.id == notes[others], item.message.toString(), caller)
            others += 1
        }
    }

    Swag.require(errors == ids.count and others == notes.count, "a message is missing", caller)
}

// Does the same for a source that begins with `start`.
private func expectAfter(start, source: string, ids: [..] const DiagnosticId, caller = #callerlocation)
{
    var text = String.from(start)
    text.append(source)
    expectViews(text.toString(), ids, caller: caller)
}

// A view that is wrong hides the names that its function declares for nothing, and no other one does.
#test
{
    expectViews("""
        func f()->maybe *s32
        {
        var v: s32
        var p: maybe *s32
        for i in 4 { p = ref v }
        return p
        }
        #main { discard f() }
        """, [.SanityErrBorrowEscape])
    expectViews("""
        func f()->maybe *s32
        {
        var v: s32
        var p: maybe *s32 = ref v
        return unwrap p
        }
        #main { discard f() }
        """, [.SanityErrBorrowEscape])
    expectViews("""
        var kept: s32
        func f()->*s32 { let unused = 1
            return ref kept }
        #main { discard f() }
        """, [.SemaErrUnusedVariable])
}

// What unknown code gave can belong to others, until the function lends it to a call.
#test
{
    expectViews("""
        struct Node { shown: maybe *s32 }
        func give(make: func()->*Node)->s32 { var v = 1
            let node = make()
            node.shown = ref v
            return v }
        var node: Node
        #main { discard give(func()->*Node => ref node) }
        """, [.SanityErrBorrowEscape])
    expectViews("""
        struct Node { shown: maybe *s32 }
        #[Swag.NoInline]
        func end(node: *Node) { node.shown = null }
        func give(make: func()->*Node)->s32 { var v = 1
            let node = make()
            node.shown = ref v
            end(node)
            return v }
        var node: Node
        #main { discard give(func()->*Node => ref node) }
        """, [])
}

// The functions that a view went through are named, except the last one.
#test
{
    expectViews("""
        #[Swag.NoInline]
        func first(p: *s32)->*s32 => p
        #[Swag.NoInline]
        func second(p: *s32)->*s32 => p
        func f()->*s32 { var v = 1
            let p = first(ref v)
            let q = second(p)
            return q }
        #main { discard f() }
        """, [.SanityErrBorrowEscape], [.SemaNoteBorrowSourceDeclaredHere, .SemaNoteBorrowPropagatedThrough])
}

// An interface shows the object, which ends with its statement when it has no name.
#test
{
    expectViews("""
        interface ISize { mtd weight()->u64, }
        struct Part { size: u64 }
        impl Part { mtd opDrop() { .size = 0 } }
        impl ISize for Part { mtd impl weight()->u64 => .size }
        #[Swag.NoInline]
        func make()->Part => Part{size: 3}
        func take(size: ISize)->u64 => size.weight()
        func give()->ISize => make()
        #main { let size: ISize = make()
            discard size.weight()
            discard take(make())
            discard give().weight() }
        """, [.SanityErrBorrowTemporary, .SanityErrBorrowTemporary])
}

// The object of an interface, and the value of an `any`, are where the variable is.
#test
{
    expectViews("""
        interface IShape {}
        struct Shape { x: s32 }
        impl IShape for Shape {}
        func f()->maybe *s32
        {
        var local: Shape
        let view: IShape = ref local
        if view is Shape as value { return ref value.x }
        return null
        }
        func g(number: s32)->maybe *s32
        {
        let value: any = number
        return catch cast(maybe *s32, value) orelse null
        }
        func pass(shape: IShape)->maybe *s32
        {
        if shape is Shape as value { return ref value.x }
        return null
        }
        #main { var shape: Shape
            discard f()
            discard g(1)
            discard pass(ref shape) }
        """, [.SanityErrBorrowEscape, .SanityErrBorrowEscape])
}

// What a cast to a type known at run time gives can refer to storage of the function.
#test
{
    expectViews("""
        func f(target: typeinfo, source: any)->maybe any => catch cast(maybe any, cast(target, source)) orelse null
        #main { discard f(s32, 1) }
        """, [.SanityErrBorrowEscape])
}

// A check that fails before an address is taken back leaves it in the memory of the caller.
#test
{
    expectViews("""
        struct Slot { shown: maybe *s32 }
        #[Swag.NoInline, Swag.Safety(.Overflow, true)]
        func add(value: u8)->u8 => value + 1
        #[Swag.NoInline]
        func through(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v
            let result = add(n)
            slot.shown = null
            return result }
        #[Swag.NoInline, Swag.Safety(.Overflow, true)]
        func direct(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v
            let result = n + 1
            slot.shown = null
            return result }
        #[Swag.NoInline, Swag.Safety(.Overflow, true)]
        func wrapped(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v
            let result = n + #wrap 1
            slot.shown = null
            return result }
        func wrong(slot: *Slot, n: u8) { var v = 1
            discard through(slot, ref v, n)
            discard direct(slot, ref v, n) }
        func right(slot: *Slot, n: u8) { var v = 1
            discard wrapped(slot, ref v, n) }
        func own(n: u8) { var slot: Slot
            if n { var v = 1
            discard direct(ref slot, ref v, n) } }
        #main { var slot: Slot
            wrong(ref slot, 1)
            right(ref slot, 1)
            own(1) }
        """, [.SanityErrBorrowEscape, .SanityErrBorrowEscape])
}

// The same for the address of a variable of the function, also when a hook fails the check. Without one, or when what
// runs in between only reads it, nothing is wrong.
#test
{
    const Start = """
        struct Slot { shown: maybe *s32 }
        struct Owner { count: s32 }
        impl Owner { mtd opDrop() { Swag.require(.count == 0) } }
        #[Swag.NoInline]
        func read(slot: *Slot)->s32 => deref (slot.shown orelse ref g_None)
        #[Swag.NoInline]
        func keep(slot: *Slot, v: *s32) { slot.shown = v }
        var g_None: s32
        var g_Slot: Slot

        """
    expectAfter(Start, """
        func checked(slot: *Slot) { var v = 1
            slot.shown = ref v
            Swag.require(v == 1)
            slot.shown = null }
        func onGlobal() { var v = 1
            g_Slot.shown = ref v
            Swag.require(v == 1)
            g_Slot.shown = null }
        func byCall(slot: *Slot) { var v = 1
            keep(slot, ref v)
            Swag.require(v == 1)
            slot.shown = null }
        func byHook(slot: *Slot) { var v = 1
            slot.shown = ref v
            scope { var o: Owner
            discard ref o }
            slot.shown = null }
        #main { checked(ref g_Slot)
            onGlobal()
            byCall(ref g_Slot)
            byHook(ref g_Slot) }
        """, [.SanityErrBorrowEscape, .SanityErrBorrowEscape, .SanityErrBorrowEscape, .SanityErrBorrowEscape])
    expectAfter(Start, """
        func cleared(slot: *Slot) { var v = 1
            slot.shown = ref v
            slot.shown = null
            Swag.require(v == 1) }
        func reading(slot: *Slot) { var v = 1
            slot.shown = ref v
            discard read(slot)
            slot.shown = null }
        struct Shared { target: maybe *s32 }
        impl Shared { mtd opPostCopy() { if let target = .target { deref target += 1 } } }
        var g_Shared: Shared
        func copied() { var v = 1
            var shared: Shared
            shared.target = ref v
            g_Shared = shared
            Swag.require(v == 2)
            g_Shared = {} }
        func inside() { var v = 1
            var slot: Slot
            slot.shown = ref v
            Swag.require(v == 1)
            discard read(ref slot) }
        func context()
        {
        var other = deref Swag.getContext()
        let old   = Swag.getContext()
        Swag.setContext(ref other)
        defer Swag.setContext(old)
        Swag.require(g_None == 0)
        }
        #main { cleared(ref g_Slot)
            reading(ref g_Slot)
            copied()
            inside()
            context() }
        """, [])
}

// A value of a type with a lifetime does not keep what its `opSet` was given. A constant text lasts, and so does a copy.
#test
{
    const Start = """
        struct Keep { text: string = "" }
        impl Keep
        {
        #[Swag.Implicit]
        mtd opSet(text: string) { .text = text }
        mtd opPostMove() {}
        }
        struct Plain { text: string = "" }
        impl Plain
        {
        #[Swag.Implicit]
        mtd opSet(text: string) { .text = text }
        }
        struct Count { count: u64 }
        impl Count
        {
        #[Swag.Implicit]
        mtd opSet(text: string) { .count = text.count }
        mtd opDrop() { .count = 0 }
        }
        func size(keep: Keep)->u64 => keep.text.count

        """
    expectAfter(Start, """
        func start(text: string)->Keep { var keep: Keep = text
            return keep }
        func give(text: string)->u64 => size(text)
        func leave()->Keep { var bytes: [4] u8
            return cast(Keep, cast(string, bytes)) }
        #main { discard start("a")
            discard give("b")
            discard leave() }
        """, [.SanityErrBorrowOwningCast, .SanityErrBorrowOwningCast, .SanityErrBorrowOwningCast])
    expectAfter(Start, """
        func start()->Keep { var keep: Keep = "a"
            return keep }
        func plain(text: string)->Plain { var plain: Plain = text
            return plain }
        func count(text: string)->Count { var count: Count = text
            return count }
        func name()->string => "d"
        func result()->Keep => name()
        #main { discard result()
            discard start()
            discard plain("b")
            discard count("c") }
        """, [])
}

// A block that a function creates leads to what it was given, which is not a block.
#test
{
    expectViews("""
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
        #[Swag.NoInline]
        func wrap(target: *s32)->*Box => create(target)
        #[Swag.NoInline]
        func release(address: *void, size: u64)
        {
        var request: Swag.AllocatorRequest
        request.address = address
        request.size    = size
        (unwrap Swag.getContext().allocator).free(ref request)
        }
        #main
        {
        var v = 1
        let box = wrap(ref v)
        release(unwrap box.target, 4)
        release(box, #sizeof(Box))
        }
        """, [.SanityErrFreeBorrowed])
}

// A function that keeps an address found in the memory of others can take one that its caller clears afterwards. So can
// one whose declaration does not say that it never does.
#test
{
    const Start = """
        struct Slot { shown: maybe *s32 }
        var g_Slot: Slot
        var g_Owner: maybe *Slot
        var g_Kept: maybe *s32
        var g_Count: s32
        #[Swag.NoInline, Swag.BorrowSummary(0, observesExternal: false)]
        func look() { let owner = g_Owner
            if owner { g_Kept = owner.shown } }
        #[Swag.NoInline, Swag.BorrowSummary(0)]
        func unsaid() {}
        #[Swag.NoInline]
        func count() { g_Count = 1 }
        struct Watcher { mark: s32 }
        impl Watcher { mtd opDrop() { look() } }
        #[Swag.NoInline]
        func byLook(slot: *Slot, v: *s32) { slot.shown = v
            look()
            slot.shown = null }
        #[Swag.NoInline]
        func byUnsaid(slot: *Slot, v: *s32) { slot.shown = v
            unsaid()
            slot.shown = null }
        #[Swag.NoInline]
        func byDrop(slot: *Slot, v: *s32) { slot.shown = v
            scope { var w: Watcher
            discard ref w }
            slot.shown = null }
        #[Swag.NoInline]
        func byCount(slot: *Slot, v: *s32) { slot.shown = v
            count()
            slot.shown = null }
        #[Swag.NoInline]
        func before(slot: *Slot, v: *s32) { look()
            slot.shown = v
            slot.shown = null
            look() }

        """
    expectAfter(Start, """
        func first() { var v = 1
            byLook(ref g_Slot, ref v) }
        func second() { var v = 1
            byUnsaid(ref g_Slot, ref v) }
        func third() { var v = 1
            byDrop(ref g_Slot, ref v) }
        #main { g_Owner = ref g_Slot
            first()
            second()
            third() }
        """, [.SanityErrBorrowEscape, .SanityErrBorrowEscape, .SanityErrBorrowEscape])
    expectAfter(Start, """
        func first() { var v = 1
            byCount(ref g_Slot, ref v) }
        func second() { var v = 1
            before(ref g_Slot, ref v) }
        #main { g_Owner = ref g_Slot
            first()
            second() }
        """, [])
}

// The declaration of a function that has code adds to what the code shows, and takes nothing back.
#test
{
    const Start = """
        struct Slot { shown: maybe *s32 }
        var g_Slot: Slot
        #[Swag.NoInline, Swag.BorrowSummary(0, into: 2, observesExternal: false)]
        func into(a, b: *Slot) { deref a = deref b }
        #[Swag.NoInline, Swag.BorrowSummary(0, stores: 2, observesExternal: false)]
        func store(_: s32, _: *Slot) {}
        #[Swag.NoInline, Swag.BorrowSummary(1, observesExternal: false)]
        func same(_: *Slot)->*Slot => ref g_Slot
        #[Swag.NoInline, Swag.BorrowSummary(0, observesExternal: false)]
        func plain(a, b: *Slot) { deref a = deref b }
        #[Swag.NoInline, Swag.BorrowSummary(0, observesExternal: false)]
        func keep(a: *Slot, b: *s32) { a.shown = b }

        """
    expectAfter(Start, """
        func first(a: *Slot) { var s: Slot
            into(a, ref s) }
        func second() { var s: Slot
            store(1, ref s) }
        func third()->*Slot { var s: Slot
            return same(ref s) }
        func fourth(a: *Slot) { var v = 1
            keep(a, ref v) }
        #main { first(ref g_Slot)
            second()
            discard third()
            fourth(ref g_Slot) }
        """, [.SanityErrBorrowEscape, .SanityErrBorrowEscape, .SanityErrBorrowEscape, .SanityErrBorrowEscape])
    expectAfter(Start, """
        func first(a: *Slot) { var s: Slot
            plain(a, ref s) }
        #main { first(ref g_Slot) }
        """, [])
}

// Declares a list that owns its nodes, whose links nobody marks.
private const ListSource = """
    struct Node { next, prev: maybe *Node, v: s32 }
    #[Swag.NoInline]
    func free(n: *Node)
    {
    var r: Swag.AllocatorRequest
    r.address = n
    r.size    = #sizeof(Node)
    (unwrap Swag.getContext().allocator).free(ref r)
    }
    #[Swag.NoInline]
    func make()->*Node
    {
    var r: Swag.AllocatorRequest
    r.size = #sizeof(Node)
    (unwrap Swag.getContext().allocator).alloc(ref r)
    let n = cast(*Node, unwrap r.address)
    deref n = {}
    return n
    }
    struct List { #[Swag.Owns] head: maybe *Node, tail: maybe *Node }
    impl List
    {
    mtd front()->*Node { let n = make()
        if .head { n.next = .head
        .head.prev, .head = n } else { .head, .tail = n }
        return n }
    mtd back()->*Node { let n = make()
        if .tail { n.prev = .tail
        .tail.next, .tail = n } else { .head, .tail = n }
        return n }
    mtd clear() { var n = .head
        while n { let next = n.next
        free(n)
        n = next }
        .head, .tail = null }
    mtd popFront() { let n = .head
        if n { .head = n.next
        free(n) } }
    mtd remove(node: *Node)
    {
    if node.prev { node.prev.next = node.next } else { .head = node.next }
    if node.next { node.next.prev = node.prev } else { .tail = node.prev }
    free(node)
    }
    mtd opDrop() { .clear() }
    }

    """

// A node that a list made and gave out is one of its own, whichever end received it. The removal of another node leaves
// it, and so does the one of a node that can be another.
#test
{
    expectAfter(ListSource, """
        func front()->s32 { var l: List
            let n = l.front()
            l.clear()
            return n.v }
        func back()->s32 { var l: List
            let n = l.back()
            l.clear()
            return n.v }
        func given(l: *List)->s32 { let n = l.front()
            l.clear()
            return n.v }
        #main { var l: List
            discard front()
            discard back()
            discard given(ref l) }
        """, [.SanityErrBorrowInvalidated, .SanityErrBorrowInvalidated, .SanityErrBorrowInvalidated])
    expectAfter(ListSource, """
        func older()->s32 { var l: List
            let n = l.front()
            discard l.front()
            l.popFront()
            return n.v }
        func newer(l: *List)->s32 { let n = l.back()
            l.popFront()
            return n.v }
        func turns()->s32 { var l: List
            var n = l.back()
            for _ in 3 { n = l.back() }
            l.popFront()
            return n.v }
        func again()->s32 { var l: List
            var n = l.front()
            l.clear()
            n = l.front()
            return n.v }
        func other(l: *List)->s32 { let a = l.back()
            let b = l.back()
            l.remove(a)
            return b.v }
        #main { var l: List
            discard older()
            discard newer(ref l)
            discard turns()
            discard again()
            discard other(ref l) }
        """, [])
}

// A use of a node after its removal is one mistake, which names the release when every path goes through it.
#test
{
    expectAfter(ListSource, """
        func always(l: *List)->s32 { let n = l.back()
            l.remove(n)
            return n.v }
        #main { var l: List
            discard always(ref l) }
        """, [.SanityErrUseAfterFree])
    expectAfter(ListSource, """
        func maybeSo(l: *List, c: bool)->s32 { let n = l.back()
            if c { l.remove(n) }
            return n.v }
        #main { var l: List
            discard maybeSo(ref l, true) }
        """, [.SanityErrBorrowInvalidated])
}

// A variable of the module that still leads to a released block gives it to the next function that reads it, also when
// some paths set it to null, or when a failure leaves first.
#test
{
    const Start = """
        var g_Block: maybe *s32
        #[Swag.NoInline]
        func free(p: *s32)
        {
        var r: Swag.AllocatorRequest
        r.address = p
        r.size    = 4
        (unwrap Swag.getContext().allocator).free(ref r)
        }
        #[Swag.NoInline]
        func renew()
        {
        var r: Swag.AllocatorRequest
        r.size = 4
        (unwrap Swag.getContext().allocator).alloc(ref r)
        g_Block = cast(*s32, unwrap r.address)
        }
        #[Swag.NoInline]
        func get()->*s32 => unwrap g_Block
        func reset() { free(unwrap g_Block)
            g_Block = null }
        func restore() { let old = unwrap g_Block
            free(old)
            g_Block = old }
        func early(c: bool) { free(unwrap g_Block)
            if c
        {
            return
        }
            g_Block = null }
        func after(c: bool) { free(unwrap g_Block)
            if c { g_Block = null } }
        func other(c: bool) { free(unwrap g_Block)
            if c { renew() } }
        func some(c: bool) { if c { free(unwrap g_Block)
            g_Block = null } }
        struct Problem { using base: Swag.BaseError }
        func never()->s32 fail { fail Problem{} }
        func failing() fail { free(unwrap g_Block)
            discard try never()
            g_Block = null }

        """
    expectAfter(Start, """
        func a() { renew()
            restore()
            Swag.require(deref get() == 1) }
        func b() { renew()
            early(true)
            Swag.require(deref get() == 1) }
        func c() { renew()
            after(false)
            Swag.require(deref get() == 1) }
        func d() { renew()
            catch { try failing() }
            Swag.require(deref get() == 1) }
        #main { a()
            b()
            c()
            d() }
        """, [.SanityErrUseAfterFree, .SanityErrUseAfterFree, .SanityErrUseAfterFree, .SanityErrUseAfterFree])
    expectAfter(Start, """
        func a() { renew()
            reset()
            renew()
            Swag.require(deref get() == 1) }
        func b() { renew()
            early(true)
            renew()
            Swag.require(deref get() == 1) }
        func c() { renew()
            some(false)
            Swag.require(deref get() == 1) }
        func d() { renew()
            after(true)
            if g_Block == null { renew() } else { g_Block = null
            renew() }
            Swag.require(deref get() == 1) }
        func e() { renew()
            early(false)
            let left = g_Block
            if left == null { renew() } }
        #main { a()
            b()
            c()
            d()
            e() }
        """, [])
}

// What something else can write is not known after a call that nothing tells about.
#test
{
    const Start = """
        var g_Block: maybe *s32
        var g_Where: maybe *maybe *s32
        var g_Hook: maybe func()
        #[Swag.NoInline]
        func free(p: *s32)
        {
        var r: Swag.AllocatorRequest
        r.address = p
        r.size    = 4
        (unwrap Swag.getContext().allocator).free(ref r)
        }
        func give()->*s32 => ref g_Other
        var g_Other: s32
        #[Swag.NoInline]
        func get()->*s32 => unwrap g_Block

        """
    expectAfter(Start, """
        func renew() { if let place = g_Where { deref place = give() } }
        func a() { free(unwrap g_Block)
            if let hook = g_Hook { hook() }
            Swag.require(deref get() == 1) }
        #main { g_Where = ref g_Block
            g_Hook = ref renew
            a() }
        """, [])
}

// Nothing is left without code when the declaration of a function is what brings those of the attributes.
#test
{
    for isDevmode in [false, true]
    {
        expectOutput("""
            #[Swag.BorrowSummary(0)]
            func same(p: *s32)->*s32 => p
            #main { var v = 3
                Swag.print(deref same(ref v)) }
            """, "3", {isDevmode: isDevmode})
    }
}
