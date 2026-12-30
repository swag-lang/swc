#global private

// Flow-sensitive nullable narrowing: when the control flow proves a `?` value is
// non-null (guards, comparisons, early exits, loops, short-circuits, ternaries), the
// value can be used where a non-null type is required, without an explicit `!`.

struct NarrowNode
{
    value: s32
    next:  maybe *NarrowNode
}

struct NarrowOwner
{
    node: maybe *NarrowNode
}

func takesPtr(p: *NarrowNode)->s32 => p.value

// A plain truthiness guard narrows inside the `then` branch.
func narrowIf(p: maybe *NarrowNode)->s32
{
    if p
    {
        return takesPtr(p)
    }
    return -1
}

// An explicit `!= null` comparison narrows the same way.
func narrowCmp(p: maybe *NarrowNode)->s32
{
    if p != null
    {
        return takesPtr(p)
    }
    return -1
}

// `== null` narrows the else side / fallthrough.
func narrowCmpElse(p: maybe *NarrowNode)->s32
{
    if p == null
    {
        return -1
    }
    return takesPtr(p)
}

// `if not p { return }` guards the remainder of the function.
func narrowEarlyReturn(p: maybe *NarrowNode)->s32
{
    if not p
    {
        return -1
    }
    return takesPtr(p)
}

// `a and b` narrows both operands in the `then` branch.
func narrowAnd(a, b: maybe *NarrowNode)->s32
{
    if a and b
    {
        return takesPtr(a) + takesPtr(b)
    }
    return -1
}

// The right side of `and` sees the left side narrowed.
func narrowAndRhs(p: maybe *NarrowNode)->bool
{
    return p and takesPtr(p) == 42
}

// `a == null or b == null` guards both operands after the early exit.
func narrowOrReturn(a, b: maybe *NarrowNode)->s32
{
    if a == null or b == null
    {
        return -1
    }
    return takesPtr(a) + takesPtr(b)
}

// A `while` condition narrows inside the body, re-proven at each iteration.
func narrowWhile(head: maybe *NarrowNode)->s32
{
    var total = 0
    var cur   = head
    while cur
    {
        total += takesPtr(cur)
        cur   = cur.next
    }
    return total
}

// Ternary branches inherit the condition's facts.
func narrowTernary(p: maybe *NarrowNode)->s32
{
    return p ? takesPtr(p) : -1
}

// The VALUE a branch produces keeps the proof too, so the join of the two branches is
// non-null and needs no second assertion. The branch frames are popped before the join
// runs, which is what used to hand back a nullable result here.
func narrowTernaryJoin(a, b: maybe *NarrowNode)->s32
{
    let chosen = a ? a : unwrap b
    return takesPtr(chosen)
}

// The same on the false side: 'a == null' proves 'a' non-null where the test fails.
func narrowTernaryJoinFalseSide(a, b: maybe *NarrowNode)->s32
{
    let chosen = a == null ? unwrap b : a
    return takesPtr(chosen)
}

// A branch the condition says nothing about keeps its nullable type, so the join stays
// nullable and the caller still has to prove it.
func narrowTernaryJoinStillNullable(a, b: maybe *NarrowNode)->s32
{
    let chosen = a ? a : b
    return chosen ? takesPtr(chosen) : -1
}

// Field access paths narrow too.
func narrowField(o: *NarrowOwner)->s32
{
    if o.node
    {
        return takesPtr(o.node)
    }
    return -1
}

impl NarrowOwner
{
    // Implicit `me`-rooted paths behave like explicit ones.
    mtd narrowAuto()->s32
    {
        if .node
        {
            return takesPtr(.node)
        }
        return -1
    }
}

// A `let` initialized from a narrowed value inherits the non-null type.
func narrowLet(p: maybe *NarrowNode)->s32
{
    if p
    {
        let q = p
        return takesPtr(q)
    }
    return -1
}

// Assigning a statically non-null value proves the path for the rest of the block.
func narrowAssignGen()->s32
{
    var node = NarrowNode{value: 7}
    var p: maybe *NarrowNode
    p = ref node
    return takesPtr(p)
}

// Reassigning from a nullable source re-nullifies, and a new guard re-narrows.
func narrowKillAssign(p, q: maybe *NarrowNode)->s32
{
    var cur = p
    if cur
    {
        var total = takesPtr(cur)
        cur = q
        if cur
        {
            total += takesPtr(cur)
        }
        return total
    }
    return -1
}

func narrowKillPair(p, q, nextP, nextQ: maybe *NarrowNode)->s32
{
    var first  = p
    var second = q
    if first and second
    {
        destructure {nextP: first, nextQ: second} = {nextP, nextQ}
        return (first?.value orelse -10) + (second?.value orelse -100)
    }
    return -1000
}

// `if let` bindings are non-null inside the block.
func narrowIfLet(o: *NarrowOwner)->s32
{
    if let n = o.node
    {
        return takesPtr(n)
    }
    return -1
}

// `!` is an assertion in operand position, so the code after it is reachable only when the
// value was present: it proves its own path for the remainder of the block, like `Swag.assert`.
func narrowNotNull(p: maybe *NarrowNode)->s32
{
    let first = p!.value
    return first + takesPtr(p)
}

// The proof covers a member path exactly like a root.
func narrowNotNullField(o: *NarrowOwner)->s32
{
    let first = o.node!.value
    return first + takesPtr(o.node)
}

// Reassigning from a nullable source kills it; the second assertion re-proves the path.
func narrowNotNullKill(p, q: maybe *NarrowNode)->s32
{
    var cur   = p
    var total = cur!.value
    cur = q
    return total + cur!.value
}

// A `!` reached only when a short-circuit decided to evaluate it proves nothing past its own
// region, so the path is still nullable afterwards.
func narrowNotNullShortCircuit(flag: bool, p: maybe *NarrowNode)->s32
{
    if flag and p!.value > 0
    {
        discard flag
    }
    return p?.value orelse -1
}

func narrowNotNullInAnd(flag: bool, p: maybe *NarrowNode)->bool
{
    return flag and (p!.value > 0 and takesPtr(p) > 0)
}

func narrowNotNullInConditional(flag: bool, p: maybe *NarrowNode)->s32
{
    return flag ? p!.value + takesPtr(p) : 0
}

func narrowNotNullInOrelse(value, p: maybe *NarrowNode)->s32
{
    return value?.value orelse p!.value + takesPtr(p)
}

impl NarrowNode
{
    mtd sameNode(other: *NarrowNode)->bool => me == other
}

func narrowNotNullInOptionalChain(p: maybe *NarrowNode)->bool
{
    return p?.sameNode(unwrap p) orelse false
}

// `Swag.assert` panics when its condition is false, so the statements after it are only
// reachable with the condition true: its facts hold for the remainder of the block.
func narrowAssert(p: maybe *NarrowNode)->s32
{
    Swag.assert(p != null)
    return takesPtr(p)
}

// The proof holds across the statements that follow it, not just the next one.
func narrowAssertAcrossStatements(p: maybe *NarrowNode)->s32
{
    Swag.assert(p != null)
    let first = takesPtr(p)
    let next  = p.next
    return first + (next ? 1 : 0) + takesPtr(p)
}

// A logical chain proves every operand it requires.
func narrowAssertAnd(a, b: maybe *NarrowNode)->s32
{
    Swag.assert(a != null and b != null)
    return takesPtr(a) + takesPtr(b)
}

// Field access paths are asserted like locals.
func narrowAssertField(o: *NarrowOwner)->s32
{
    Swag.assert(o.node != null)
    return takesPtr(o.node)
}

// Reassigning from a nullable source kills the asserted fact; a second assert re-proves it.
func narrowAssertKill(p, q: maybe *NarrowNode)->s32
{
    var cur = p
    Swag.assert(cur != null)
    var total = takesPtr(cur)

    cur = q
    Swag.assert(cur != null)
    return total + takesPtr(cur)
}

// An assertion inside a nested block does not outlive it.
func narrowAssertScoped(p: maybe *NarrowNode)->s32
{
    scope
    {
        Swag.assert(p != null)
        discard takesPtr(p)
    }

    if p
    {
        return takesPtr(p)
    }
    return -1
}

#test
{
    var node  = NarrowNode{value: 42}
    var node2 = NarrowNode{value: 8}
    node.next = ref node2

    Swag.require(narrowIf(ref node) == 42)
    Swag.require(narrowIf(null) == -1)
    Swag.require(narrowCmp(ref node) == 42)
    Swag.require(narrowCmp(null) == -1)
    Swag.require(narrowCmpElse(ref node) == 42)
    Swag.require(narrowCmpElse(null) == -1)
    Swag.require(narrowEarlyReturn(ref node) == 42)
    Swag.require(narrowEarlyReturn(null) == -1)
    Swag.require(narrowAnd(ref node, ref node2) == 50)
    Swag.require(narrowAnd(ref node, null) == -1)
    Swag.require(narrowAnd(null, ref node2) == -1)
    Swag.require(narrowAndRhs(ref node))
    Swag.require(not narrowAndRhs(ref node2))
    Swag.require(not narrowAndRhs(null))
    Swag.require(narrowOrReturn(ref node, ref node2) == 50)
    Swag.require(narrowOrReturn(null, ref node2) == -1)
    Swag.require(narrowWhile(ref node) == 50)
    Swag.require(narrowWhile(null) == 0)
    Swag.require(narrowTernary(ref node) == 42)
    Swag.require(narrowTernary(null) == -1)

    var owner = NarrowOwner{node: ref node}
    Swag.require(narrowField(ref owner) == 42)
    Swag.require(owner.narrowAuto() == 42)
    Swag.require(narrowIfLet(ref owner) == 42)

    var emptyOwner: NarrowOwner
    Swag.require(narrowField(ref emptyOwner) == -1)
    Swag.require(emptyOwner.narrowAuto() == -1)
    Swag.require(narrowIfLet(ref emptyOwner) == -1)

    Swag.require(narrowLet(ref node) == 42)
    Swag.require(narrowLet(null) == -1)
    Swag.require(narrowAssignGen() == 7)
    Swag.require(narrowKillAssign(ref node, ref node2) == 50)
    Swag.require(narrowKillAssign(ref node, null) == 42)
    Swag.require(narrowKillAssign(null, ref node2) == -1)
    Swag.require(narrowNotNull(ref node) == 84)
    Swag.require(narrowNotNullField(ref owner) == 84)
    Swag.require(narrowNotNullKill(ref node, ref node2) == 50)
    Swag.require(narrowNotNullShortCircuit(true, ref node) == 42)
    Swag.require(narrowNotNullShortCircuit(false, null) == -1)
    Swag.require(narrowNotNullInAnd(true, ref node))
    Swag.require(not narrowNotNullInAnd(false, null))
    Swag.require(narrowNotNullInConditional(true, ref node) == 84)
    Swag.require(narrowNotNullInConditional(false, null) == 0)
    Swag.require(narrowNotNullInOrelse(ref node, null) == 42)
    Swag.require(narrowNotNullInOrelse(null, ref node) == 84)
    Swag.require(narrowNotNullInOptionalChain(ref node))
    Swag.require(not narrowNotNullInOptionalChain(null))

    Swag.require(narrowAssert(ref node) == 42)
    Swag.require(narrowAssertAcrossStatements(ref node) == 85)
    Swag.require(narrowAssertAnd(ref node, ref node2) == 50)
    Swag.require(narrowAssertField(ref owner) == 42)
    Swag.require(narrowAssertKill(ref node, ref node2) == 50)
    Swag.require(narrowAssertScoped(ref node) == 42)

    Swag.require(narrowTernaryJoin(ref node, ref node2) == 42)
    Swag.require(narrowTernaryJoin(null, ref node2) == 8)
    Swag.require(narrowTernaryJoinFalseSide(ref node, ref node2) == 42)
    Swag.require(narrowTernaryJoinFalseSide(null, ref node2) == 8)
    Swag.require(narrowTernaryJoinStillNullable(ref node, ref node2) == 42)
    Swag.require(narrowTernaryJoinStillNullable(null, null) == -1)
}

func lendOwner(owner: *NarrowOwner) { discard owner }

#test
{
    var first  = NarrowNode{value: 7}
    var second = NarrowNode{value: 8}

    let missingFirst  = narrowKillPair(ref first, ref second, null, ref second)
    let missingSecond = narrowKillPair(ref first, ref second, ref first, null)
    let missingBoth   = narrowKillPair(ref first, ref second, null, null)
    let presentBoth   = narrowKillPair(ref first, ref second, ref first, ref second)
    let absentGuard   = narrowKillPair(null, ref second, ref first, ref second)

    Swag.require(missingFirst == -2)
    Swag.require(missingSecond == -93)
    Swag.require(missingBoth == -110)
    Swag.require(presentBoth == 15)
    Swag.require(absentGuard == -1000)
}

// Lending a struct in the true branch drops what was proven about its fields there, and after
// the `if`. The false branch never lends it, so the proof made before the `if` still holds in it.
func narrowElseKeepsProof(lend: bool)->s32
{
    var node:  NarrowNode  = NarrowNode{value: 7}
    var owner: NarrowOwner = NarrowOwner{node: ref node}
    if not owner.node
    {
        return 0
    }

    if lend
    {
        lendOwner(ref owner)
    }
    else
    {
        return owner.node.value
    }

    return 1
}

#test
{
    Swag.require(narrowElseKeepsProof(false) == 7)
    Swag.require(narrowElseKeepsProof(true) == 1)
}
