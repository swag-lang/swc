#global private

// '?.' optional chaining: the whole postfix chain is skipped when the tested value
// is null. The chain result is either nullable-capable (carries the null outcome),
// void (statement), or handed to an immediate 'orelse' fallback.

struct OptChainInner
{
    count: s64
}

struct OptChainNode
{
    value: s32
    ratio: f32
    ok:    bool
    name:  string = ""
    inner: OptChainInner
    next:  maybe *OptChainNode
}

impl OptChainNode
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

interface IOptChain
{
    mtd get()->s32
}

impl IOptChain for OptChainNode
{
    mtd impl get()->s32 => .value
}

var g_optChainNode:  OptChainNode
var g_optChainOther: OptChainNode

func optChainGet(use: bool)->maybe *OptChainNode
{
    if use
    {
        return ref g_optChainNode
    }
    return null
}

// Fused with 'orelse': scalar results flow through untested.
func optChainScalar(use: bool)->s32
{
    return optChainGet(use)?.value orelse -1
}

// A false/zero produced value is NOT the null outcome: it must flow through.
func optChainBool(use: bool)->bool
{
    return optChainGet(use)?.ok orelse true
}

func optChainFloat(use: bool)->f32
{
    return optChainGet(use)?.ratio orelse -1.5
}

// Deep chain through a struct value field.
func optChainDeep(use: bool)->s64
{
    return optChainGet(use)?.inner.count orelse -1
}

// Method call through '?.'.
func optChainMethod(use: bool)->s32
{
    return optChainGet(use)?.bump() orelse -1
}

// Void method call: the chain is a statement.
func optChainVoidCall(use: bool)
{
    let node = optChainGet(use)
    node?.reset()
}

// Nullable-capable results carry the null outcome in their own type.
func optChainNullablePtr(use: bool)->maybe *OptChainNode
{
    return optChainGet(use)?.next
}

// Wide nullable-capable result (string): the null outcome is a null string.
func optChainString(use: bool)->maybe string
{
    return optChainGet(use)?.name
}

// Two '?.' links in one chain.
func optChainTwoLinks(use: bool)->s32
{
    return optChainGet(use)?.next?.value orelse -1
}

// A '?.' chain used as a condition.
func optChainCondition(use: bool)->bool
{
    if optChainGet(use)?.next
    {
        return true
    }
    return false
}

// Interface method through '?.'.
func optChainInterface(itf: maybe IOptChain)->s32
{
    return itf?.get() orelse -1
}

// A redundant '?.' inside a narrowed region stays valid.
func optChainNarrowedRedundant(p: maybe *OptChainNode)->s32
{
    if p == null
    {
        return -1
    }
    return p?.value orelse -2
}

#test
{
    g_optChainNode.value       = 42
    g_optChainNode.ratio       = 2.5
    g_optChainNode.ok          = false
    g_optChainNode.name        = "hello"
    g_optChainNode.inner.count = 7
    g_optChainNode.next        = ref g_optChainOther
    g_optChainOther.value      = 9

    Swag.require(optChainScalar(true) == 42)
    Swag.require(optChainScalar(false) == -1)
    Swag.require(optChainBool(true) == false)
    Swag.require(optChainBool(false) == true)
    Swag.require(optChainFloat(true) == 2.5)
    Swag.require(optChainFloat(false) == -1.5)
    Swag.require(optChainDeep(true) == 7)
    Swag.require(optChainDeep(false) == -1)
}

#test
{
    g_optChainNode.value = 42
    Swag.require(optChainMethod(true) == 43)
    Swag.require(optChainMethod(false) == -1)

    optChainVoidCall(true)
    Swag.require(g_optChainNode.value == 0)
    g_optChainNode.value = 5
    optChainVoidCall(false)
    Swag.require(g_optChainNode.value == 5)
}

#test
{
    g_optChainNode.name   = "hello"
    g_optChainNode.next   = ref g_optChainOther
    g_optChainOther.value = 9

    Swag.require(optChainNullablePtr(true) == ref g_optChainOther)
    Swag.require(optChainNullablePtr(false) == null)
    Swag.require(optChainString(true) == "hello")
    Swag.require(optChainString(false) == null)
    Swag.require(optChainTwoLinks(true) == 9)
    Swag.require(optChainTwoLinks(false) == -1)
    Swag.require(optChainCondition(true))
    Swag.require(not optChainCondition(false))

    g_optChainNode.next = null
    Swag.require(optChainTwoLinks(true) == -1)
    Swag.require(not optChainCondition(true))
    g_optChainNode.next = ref g_optChainOther

    g_optChainNode.value = 42
    Swag.require(optChainInterface(cast(IOptChain, g_optChainNode)) == 42)
    Swag.require(optChainInterface(null) == -1)
    Swag.require(optChainNarrowedRedundant(ref g_optChainNode) == 42)
    Swag.require(optChainNarrowedRedundant(null) == -1)
}
