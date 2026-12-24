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

// A view that is wrong hides the names that its function declares for nothing, and no other one does.
#test
{
    expectViews("""func f()->maybe *s32
{
    var v: s32
    var p: maybe *s32
    for i in 4 { p = ref v }
    return p
}
#main { discard f() }""", [.SanityErrBorrowEscape])
    expectViews("""func f()->maybe *s32
{
    var v: s32
    var p: maybe *s32 = ref v
    return unwrap p
}
#main { discard f() }""", [.SanityErrBorrowEscape])
    expectViews("""var kept: s32
func f()->*s32 { let unused = 1; return ref kept }
#main { discard f() }""", [.SemaErrUnusedVariable])
}

// What unknown code gave can belong to others, until the function lends it to a call.
#test
{
    expectViews("""struct Node { shown: maybe *s32 }
func give(make: func()->*Node)->s32 { var v = 1; let node = make(); node.shown = ref v; return v }
var node: Node
#main { discard give(func()->*Node => ref node) }""", [.SanityErrBorrowEscape])
    expectViews("""struct Node { shown: maybe *s32 }
#[Swag.NoInline]
func end(node: *Node) { node.shown = null }
func give(make: func()->*Node)->s32 { var v = 1; let node = make(); node.shown = ref v; end(node); return v }
var node: Node
#main { discard give(func()->*Node => ref node) }""", [])
}

// The functions that a view went through are named, except the last one.
#test
{
    expectViews("""#[Swag.NoInline]
func first(p: *s32)->*s32 => p
#[Swag.NoInline]
func second(p: *s32)->*s32 => p
func f()->*s32 { var v = 1; let p = first(ref v); let q = second(p); return q }
#main { discard f() }""", [.SanityErrBorrowEscape], [.SemaNoteBorrowSourceDeclaredHere, .SemaNoteBorrowPropagatedThrough])
}

// An interface shows the object, which ends with its statement when it has no name.
#test
{
    expectViews("""interface ISize { mtd weight()->u64; }
struct Part { size: u64 }
impl Part { mtd opDrop() { .size = 0 } }
impl ISize for Part { mtd impl weight()->u64 => .size }
#[Swag.NoInline]
func make()->Part => Part{size: 3}
func take(size: ISize)->u64 => size.weight()
func give()->ISize => make()
#main { let size: ISize = make(); discard size.weight(); discard take(make()); discard give().weight() }""", [.SanityErrBorrowTemporary, .SanityErrBorrowTemporary])
}

// The object of an interface, and the value of an `any`, are where the variable is.
#test
{
    expectViews("""interface IShape {}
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
#main { var shape: Shape; discard f(); discard g(1); discard pass(ref shape) }""", [.SanityErrBorrowEscape, .SanityErrBorrowEscape])
}

// What a cast to a type known at run time gives can refer to storage of the function.
#test
{
    expectViews("""func f(target: typeinfo, source: any)->maybe any => catch cast(maybe any, cast(target, source)) orelse null
#main { discard f(s32, 1) }""", [.SanityErrBorrowEscape])
}

// A check that fails before an address is taken back leaves it in the memory of the caller.
#test
{
    expectViews("""struct Slot { shown: maybe *s32 }
#[Swag.NoInline, Swag.Safety(.Overflow, true)]
func add(value: u8)->u8 => value + 1
#[Swag.NoInline]
func through(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v; let result = add(n); slot.shown = null; return result }
#[Swag.NoInline, Swag.Safety(.Overflow, true)]
func direct(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v; let result = n + 1; slot.shown = null; return result }
#[Swag.NoInline, Swag.Safety(.Overflow, true)]
func wrapped(slot: *Slot, v: *s32, n: u8)->u8 { slot.shown = v; let result = n + #wrap 1; slot.shown = null; return result }
func wrong(slot: *Slot, n: u8) { var v = 1; discard through(slot, ref v, n); discard direct(slot, ref v, n) }
func right(slot: *Slot, n: u8) { var v = 1; discard wrapped(slot, ref v, n) }
func own(n: u8) { var slot: Slot; if n { var v = 1; discard direct(ref slot, ref v, n) } }
#main { var slot: Slot; wrong(ref slot, 1); right(ref slot, 1); own(1) }""", [.SanityErrBorrowEscape, .SanityErrBorrowEscape])
}

// A block that a function creates leads to what it was given, which is not a block.
#test
{
    expectViews("""struct Box { target: maybe *s32 }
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
}""", [.SanityErrFreeBorrowed])
}
