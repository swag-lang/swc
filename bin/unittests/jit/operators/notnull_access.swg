#global private

// The postfix '!' not-null assertion: the mirror of '?.'. Both test for null; '?.'
// skips the rest of the chain, '!' asserts the value is there and panics under safety
// when it is not. What follows then runs on a non-null value, so the result keeps its
// plain type instead of carrying a null outcome. Being postfix, '!' chains with '.',
// '[' and '('.

struct NotNullInner
{
    count: s64
}

struct NotNullNode
{
    value: s32
    name:  string = ""
    inner: NotNullInner
    next:  maybe *NotNullNode
}

impl NotNullNode
{
    mtd bump()->s32
    {
        .value += 1
        return .value
    }

    mtd reset()
    {
        .value = 0
    }
}

interface INotNullAccess
{
    mtd get()->s32
}

impl INotNullAccess for NotNullNode
{
    mtd impl get()->s32 => .value
}

var g_notNullNode:  NotNullNode
var g_notNullOther: NotNullNode

func notNullGet()->maybe *NotNullNode => ref g_notNullNode

// A scalar result stays a scalar: no 'orelse' is needed, unlike '?.'.
func notNullScalar()->s32 => notNullGet()!.value

// The member type is preserved through the assertion.
func notNullString()->string => notNullGet()!.name

// Nested field paths resolve on the proven value.
func notNullNested()->s64 => notNullGet()!.inner.count

// Methods and void calls go through the same receiver materialization.
func notNullMethod()->s32 => notNullGet()!.bump()

func notNullVoidCall()
{
    notNullGet()!.reset()
}

// Several links in one chain each assert their own left side.
func notNullTwoLinks()->s32 => notNullGet()!.next!.value

// Mixed with '?.': the skip outcome still governs the chain, so the scalar result
// needs the 'orelse' the optional chain requires.
func notNullMixedWithOptional(node: maybe *NotNullNode)->s32 => node?.next!.value orelse -1

// Interfaces dereference their itable the same way.
func notNullInterface(itf: maybe INotNullAccess)->s32 => itf!.get()

// Tolerated on an already proven value: the flow got there first.
func notNullRedundant(node: maybe *NotNullNode)->s32
{
    if node == null
    {
        return -1
    }
    return node.value
}

// 'unwrap' binds the proven value without a following access.
func notNullBinding()->s32
{
    let node = unwrap notNullGet()
    return node.value
}

// Indexing and calling a proven value.
func notNullIndex(buffer: maybe [*] s32)->s32 => buffer![1]

func notNullCall(fn: maybe func()->s32)->s32 => fn!()

// The dereference applies to the proven pointer.
func notNullDeref(value: maybe *s32)->s32 => deref unwrap value

// A binding to a nullable slot is asserted through its reference layer: what an
// 'opIndex' hands back is as nullable as the slot, and the assertion strips the flag
// inside the reference so the member access still reaches the object.
alias NotNullSlot = maybe *NotNullNode

struct NotNullBox
{
    slot: NotNullSlot
}

impl NotNullBox
{
    mtd const at()->*const NotNullSlot => ref .slot
    mtd atMut()->*NotNullSlot => ref .slot
}

func notNullThroughConstRef(box: *NotNullBox)->s32
{
    let bound = box.at()
    return (deref bound)!.value
}

func notNullThroughRef(box: *NotNullBox)->s32
{
    let bound = box.atMut()
    return (deref bound)!.inner.count == 7 ? (deref bound)!.value : -1
}

// The first '[]' reads the nullable pointer stored in the slot. The assertion discharges
// its proof, and the following member access reads or writes the pointed object.
func notNullDerefThroughRef(box: *NotNullBox)->s32
{
    let bound = box.at()
    return (deref bound)!.value
}

func notNullWriteThroughRef(box: *NotNullBox, newValue: s32)
{
    let bound = box.atMut()
    (deref bound)!.value = newValue
}

// A cast whose source is asserted first: the assertion binds tighter than the cast.
func notNullCastOperand(raw: maybe *void)->s32
{
    let typed = cast(*NotNullNode, unwrap raw)
    return typed.value
}

// 'unwrap' asserts the successful result after error management.
func notNullFallible(fails: bool)->maybe *NotNullNode fail
{
    if fails
    {
        fail Swag.BaseError{"no node"}
    }
    return ref g_notNullNode
}

func notNullAfterExpect()->s32 => (unwrap expect notNullFallible(false)).value

// An assignment through '!.' writes to the proven storage.
func notNullAssign(newValue: s32)
{
    notNullGet()!.value = newValue
}

#test
{
    g_notNullNode.value  = 42
    g_notNullNode.name   = "hello"
    g_notNullNode.inner  = {count: 7}
    g_notNullNode.next   = ref g_notNullOther
    g_notNullOther.value = 9

    Swag.require(notNullScalar() == 42)
    Swag.require(notNullString() == "hello")
    Swag.require(notNullNested() == 7)
    Swag.require(notNullTwoLinks() == 9)
    Swag.require(notNullInterface(cast(INotNullAccess, g_notNullNode)) == 42)
    Swag.require(notNullRedundant(ref g_notNullNode) == 42)
    Swag.require(notNullRedundant(null) == -1)
    Swag.require(notNullMixedWithOptional(ref g_notNullNode) == 9)
    Swag.require(notNullMixedWithOptional(null) == -1)
}

#test
{
    g_notNullNode.value = 42
    Swag.require(notNullMethod() == 43)

    notNullVoidCall()
    Swag.require(g_notNullNode.value == 0)

    notNullAssign(5)
    Swag.require(g_notNullNode.value == 5)
}

#test
{
    g_notNullNode.value = 42
    Swag.require(notNullBinding() == 42)
    Swag.require(notNullAfterExpect() == 42)
    Swag.require(notNullCastOperand(ref g_notNullNode) == 42)

    var values = [7_s32, 8, 9]
    Swag.require(notNullIndex(values.buffer) == 8)

    var single = 11_s32
    Swag.require(notNullDeref(ref single) == 11)

    var box = NotNullBox{slot: ref g_notNullNode}
    Swag.require(notNullThroughConstRef(ref box) == 42)
    Swag.require(notNullThroughRef(ref box) == 42)
    Swag.require(notNullDerefThroughRef(ref box) == 42)

    notNullWriteThroughRef(ref box, 17)
    Swag.require(g_notNullNode.value == 17)
    g_notNullNode.value = 42

    func twelve()->s32 => 12
    Swag.require(notNullCall(ref twelve) == 12)
}
