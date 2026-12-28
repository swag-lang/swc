#global private

// 'return local' transfers ownership out of the function: the value is bit-copied into
// the caller's storage, 'opPostMove' restores its invariants there, and the local's
// scope-exit drop is elided, so the resource is released exactly once, by the caller.
// Only a local observed by a 'defer' body or a closure cannot move: the return then
// deep-copies ('opPostCopy') and the local drops normally.
//
// 'Tracked' carries padding so it returns through the indirect (sret) path, which is
// where the copy and its lifecycle hook run. 'SmallTracked' fits a register: that
// direct path transfers the bits without any hook and still elides the local's drop.
//
// Every maker reads the mutable 'g_seed' so the calls cannot be constant-folded: the
// hook counters must be observable at runtime.

var DropCount:     u32 = 0
var DropTrace:     s64 = 0
var PostCopyCount: u32 = 0
var PostMoveCount: u32 = 0
var g_seed:        s32 = 0
var g_sink:        s32 = 0
var g_cond = true

func resetHooks(seed: s32)
{
    DropCount     = 0
    DropTrace     = 0
    PostCopyCount = 0
    PostMoveCount = 0
    g_seed        = seed
}

struct Tracked
{
    value: s32 = 5
    a:     s64
    b:     s64
}

impl Tracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }

    mtd opPostCopy()
    {
        PostCopyCount += 1
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
    }
}

struct SmallTracked
{
    value: s32 = 5
}

impl SmallTracked
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .value)
    }
}

// A releasable resource without 'opPostCopy': the shape that used to dangle, because
// the old return copied the bits and still dropped the local.
struct Resource
{
    id:  s32
    pad: [3] s64
}

impl Resource
{
    mtd opDrop()
    {
        DropCount += 1
        DropTrace = DropTrace * 100 + cast(s64, .id)
    }
}

func fillResource(res: *Resource, id: s32)
{
    res.id = id
}

func makeResource()->Resource
{
    var result: Resource
    fillResource(ref result, g_seed)
    return result
}

func makeTracked()->Tracked
{
    var result: Tracked
    result.value = g_seed
    return result
}

func forwardTracked()->Tracked
{
    return makeTracked()
}

func makeTrackedBranch()->Tracked
{
    var result: Tracked
    result.value = g_seed
    if g_cond
    {
        return result
    }
    g_sink = result.value
    return result
}

func makeTrackedDeferred()->Tracked
{
    var result: Tracked
    result.value = g_seed
    defer g_sink = result.value
    return result
}

#[Swag.NoInline]
func makeTrackedEscapedThenDeferred()->Tracked
{
    var result: Tracked
    let pointer = ref result
    pointer.value = g_seed
    defer g_sink = result.value
    return result
}

func makeSmallTracked()->SmallTracked
{
    var result: SmallTracked
    result.value = g_seed
    return result
}

// 'NoInline' pins the sret path: this maker exists to observe the real return slot.
#[Swag.NoInline]
func makeTrackedRetval()->Tracked
{
    var result: #returntype
    result.value = g_seed
    return result
}

#[Swag.Inline]
func makeTrackedInline()->Tracked
{
    var result: Tracked
    result.value = g_seed
    return result
}

var g_Template = Tracked{41, 0, 0}

#[Swag.Inline]
func readTemplateInline()->Tracked
{
    return g_Template
}

// A drop-only local moves out: released exactly once, by the caller, with the bits intact.
#test
{
    resetHooks(7)
    scope
    {
        var x = makeResource()
        Swag.require(x.id == 7)
    }
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 7)
}

// A full-lifecycle local that is returned is built in the caller's storage: nothing
// moves on the way out, and nothing is ever copied.
#test
{
    resetHooks(9)
    scope
    {
        var x = makeTracked()
        Swag.require(x.value == 9)
    }
    Swag.require(PostMoveCount == 0)
    Swag.require(PostCopyCount == 0)
    Swag.require(DropCount == 1)
}

// Forwarding an owned call result moves it again instead of deep-copying it.
#test
{
    resetHooks(11)
    scope
    {
        var x = forwardTracked()
        Swag.require(x.value == 11)
    }
    Swag.require(PostCopyCount == 0)
    Swag.require(DropCount == 1)
}

// Each return site moves independently, branch or not.
#test
{
    resetHooks(13)
    g_cond = true
    scope
    {
        var x = makeTrackedBranch()
        Swag.require(x.value == 13)
    }
    Swag.require(PostCopyCount == 0)
    Swag.require(DropCount == 1)

    resetHooks(17)
    g_cond = false
    scope
    {
        var x = makeTrackedBranch()
        Swag.require(x.value == 17)
    }
    Swag.require(g_sink == 17)
    Swag.require(PostCopyCount == 0)
    Swag.require(DropCount == 1)
}

// A 'defer' still observes the local after the return: the value is copied out and the
// local keeps its normal scope-exit drop.
#test
{
    resetHooks(19)
    g_sink = 0
    scope
    {
        var x = makeTrackedDeferred()
        Swag.require(x.value == 19)
    }
    Swag.require(g_sink == 19)
    Swag.require(PostCopyCount == 1)
    Swag.require(DropCount == 2)
}

// A register-returned struct transfers its bits without any hook; the local's drop is
// still elided, so ownership stays single.
#test
{
    resetHooks(21)
    scope
    {
        var x = makeSmallTracked()
        Swag.require(x.value == 21)
    }
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 21)
}

// A '#returntype' local is built straight in the caller's slot: returning it runs no
// hook at all — no copy, no move, and the only drop is the caller's. The return used to
// copy the slot onto itself and run 'opPostCopy' on it, duplicating the ownership the
// slot already held.
#test
{
    resetHooks(27)
    scope
    {
        var x = makeTrackedRetval()
        Swag.require(x.value == 27)
    }
    Swag.require(PostMoveCount == 0)
    Swag.require(PostCopyCount == 0)
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 27)
}

// An inlined return of a local builds it in the result slot, the declared variable: nothing
// moves and the local's drop is elided. When the expansion is a real call (for example when
// backend optimization is disabled) the consumer copy disappears, so only the ownership
// invariants are pinned: no move, at most one consumer copy, one drop.
#test
{
    resetHooks(23)
    scope
    {
        var x = makeTrackedInline()
        Swag.require(x.value == 23)
    }
    Swag.require(PostMoveCount == 0)
    Swag.require(PostCopyCount <= 1)
    Swag.require(DropCount == 1)
}

// An inlined return of a live lvalue deep-copies it: the source stays untouched, no
// move runs, and only the declared variable is dropped. The number of copies depends
// on whether the expansion is a real call (for example when backend optimization is disabled).
#test
{
    resetHooks(0)
    scope
    {
        var x = readTemplateInline()
        Swag.require(x.value == 41)
        x.value = 1
    }
    Swag.require(g_Template.value == 41)
    Swag.require(PostCopyCount >= 1)
    Swag.require(PostMoveCount == 0)
    Swag.require(DropCount == 1)
    Swag.require(DropTrace == 1)
}

// Ownership stays one-to-one across repeated calls.
#test
{
    resetHooks(3)
    for _ in 8
    {
        var x = makeResource()
        g_sink += x.id
    }
    Swag.require(DropCount == 8)
}

// A known address escape must not hide a later deferred observer of the local.
#test
{
    resetHooks(29)
    g_sink = 0
    scope
    {
        var value = makeTrackedEscapedThenDeferred()
        Swag.require(value.value == 29)
    }
    Swag.require(g_sink == 29)
    Swag.require(PostCopyCount == 1)
    Swag.require(DropCount == 2)
}
