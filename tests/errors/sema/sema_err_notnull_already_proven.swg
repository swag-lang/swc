#global private

// A '!' is an assertion written in operand position, so it proves its operand for the rest of
// the enclosing block. A second one on the same path asserts what the first already established:
// it costs a guard that can never fire, and it hides what really proves the value present.

struct NotNullProvenNode
{
    value: s32
    next:  maybe *NotNullProvenNode
}

// The dominating null test is the proof; the assertion adds nothing.
func notNullAfterGuard(node: maybe *NotNullProvenNode)->s32
{
    if node == null
    {
        return 0
    }
    return node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// 'Swag.assert' reads as a precondition and proves the path for the remainder of the block.
func notNullAfterAssert(node: maybe *NotNullProvenNode)->s32
{
    Swag.assert(node != null)
    return node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// The first '!' is the proof: every later one on the same path is dead.
func notNullTwiceOnPath(node: maybe *NotNullProvenNode)->s32
{
    let first = node!.value
    return first + node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// A member path is proven exactly like a root.
func notNullTwiceOnMemberPath(node: *NotNullProvenNode)->s32
{
    let first = node.next!.value
    return first + node.next!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// A value whose declared type is already non-null has nothing to assert.
func notNullOnNonNullDeclared(node: *NotNullProvenNode)->s32
{
    return node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// An assertion inside a branch belongs to that branch, but the statement after the 'if' is
// reached only through it, so the proof carries.
func notNullProvenBySoleBranch(node: maybe *NotNullProvenNode)->s32
{
    if node == null
    {
        return 0
    }
    else
    {
        discard node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
    }
    return node.value
}

// An inlined body is judged at a call site it did not choose, so the clone is not reported --
// but the caller writing the redundant '!' in its own source still is.
#[Swag.Inline]
func notNullReadInline(node: *NotNullProvenNode)->s32 => node.value

#[Swag.NoInline]
func notNullReportedInlineArgument(node: *NotNullProvenNode)->s32
{
    return notNullReadInline(unwrap node)     // swc-expected-error {{sema_err_notnull_already_proven}}
}

// A reassignment drops the proof, so the second assertion is needed again and is not reported.
func notNullReassigned(a: maybe *NotNullProvenNode, b: maybe *NotNullProvenNode)->s32
{
    var cur   = a
    let first = cur!.value
    cur = b
    return first + cur!.value
}

// A '!' in a short-circuit branch proves the rest of that branch, but not the following statement.
func notNullUnderShortCircuit(flag: bool, node: maybe *NotNullProvenNode)->s32
{
    if flag and node!.value > 0
    {
        discard flag
    }
    return node!.value
}

func notNullTwiceUnderShortCircuit(flag: bool, node: maybe *NotNullProvenNode)->bool
{
    return flag and (node!.value > 0 and node!.value > 1)     // swc-expected-error {{sema_err_notnull_already_proven}}
}

func notNullUnderFallback(node: maybe *NotNullProvenNode)->s32
{
    let first = node?.value orelse node!.value
    return first + node!.value
}

func notNullTwiceUnderFallback(node: maybe *NotNullProvenNode)->s32
{
    return node?.value orelse node!.value + node!.value     // swc-expected-error {{sema_err_notnull_already_proven}}
}

func notNullUnderConditional(flag: bool, node: maybe *NotNullProvenNode)->s32
{
    let first = flag ? node!.value : 0
    return first + node!.value
}

func notNullTwiceUnderConditional(flag: bool, node: maybe *NotNullProvenNode)->s32
{
    return flag ? node!.value + node!.value : 0     // swc-expected-error {{sema_err_notnull_already_proven}}
}

impl NotNullProvenNode
{
    mtd sameNode(other: *NotNullProvenNode)->bool     => me == other
    mtd sameNodes(lhs, rhs: *NotNullProvenNode)->bool => lhs == rhs
}

func notNullUnderOptionalChain(node: maybe *NotNullProvenNode)->bool
{
    return node?.sameNodes(unwrap node, unwrap node)     // swc-expected-error {{sema_err_notnull_already_proven}}
}

func notNullDoesNotEscapeOptionalChain(node: maybe *NotNullProvenNode)->s32
{
    let same = node?.sameNode(unwrap node) orelse false
    return (same ? 1 : 0) + node!.value
}

func unwrapAlreadyPresent(node: *NotNullProvenNode)->*NotNullProvenNode
{
    return unwrap node     // swc-expected-error {{sema_err_notnull_already_proven}}
}
