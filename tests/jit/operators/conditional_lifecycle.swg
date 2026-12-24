#global private

// A conditional expression selecting a struct forwards the winning operand's storage,
// so binding its result is a deep copy: 'opPostCopy' runs on the new binding and the
// selected operand keeps its own resources. Before the fix the binding was a raw bit
// copy — it aliased the winning variable's resources, and its scope-exit drop released
// them under the still-live source.
//
// 'opPostCopy' adds 10 to the value so the assertions can tell which storage the hook
// ran on: the binding must observe the increment, the source must not.
//
// The selected temporary arm is copied and then dropped in its producing branch.

var DropCount:     u32 = 0
var DropTrace:     s64 = 0
var PostCopyCount: u32 = 0
var PostMoveCount: u32 = 0
var g_pick = false

func resetHooks()
{
    DropCount     = 0
    DropTrace     = 0
    PostCopyCount = 0
    PostMoveCount = 0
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
        .value        += 10
    }

    mtd opPostMove()
    {
        PostMoveCount += 1
    }
}

#[Swag.NoInline]
func makeTracked(v: s32)->Tracked
{
    var result: Tracked
    result.value = v
    return result
}

// Selecting the lvalue arm copies it: the binding sees the post-copy, the source does
// not, and each owner drops its own value exactly once.
#test
{
    resetHooks()
    g_pick = false
    scope
    {
        var source = makeTracked(1)
        scope
        {
            let picked = g_pick ? makeTracked(2) : source
            Swag.require(picked.value == 11)
            Swag.require(source.value == 1)
            Swag.require(PostCopyCount == 1)
        }
        Swag.require(source.value == 1)
        Swag.require(DropCount == 1)
    }
    Swag.require(DropCount == 2)
    Swag.require(DropTrace == 1101)
}

// The selected temporary is released after copying it; the untouched lvalue keeps its resources.
#test
{
    resetHooks()
    g_pick = true
    scope
    {
        var source = makeTracked(1)
        scope
        {
            let picked = g_pick ? makeTracked(2) : source
            Swag.require(picked.value == 12)
            Swag.require(source.value == 1)
            Swag.require(PostCopyCount == 1)
            Swag.require(DropCount == 1 and DropTrace == 2)
        }
        Swag.require(DropCount == 2 and DropTrace == 212)
    }
    Swag.require(DropCount == 3)
    Swag.require(DropTrace == 21201)
}

// Two lvalue arms: whichever wins is copied, the loser is not touched.
#test
{
    resetHooks()
    g_pick = false
    scope
    {
        var left  = makeTracked(3)
        var right = makeTracked(4)
        scope
        {
            let picked = g_pick ? left : right
            Swag.require(picked.value == 14)
            Swag.require(PostCopyCount == 1)
        }
        Swag.require(left.value == 3)
        Swag.require(right.value == 4)
        Swag.require(DropCount == 1)
    }
    Swag.require(DropCount == 3)
}

// 'var' binds the same way as 'let'.
#test
{
    resetHooks()
    g_pick = false
    scope
    {
        var source = makeTracked(6)
        scope
        {
            var picked = g_pick ? makeTracked(7) : source
            Swag.require(picked.value == 16)
            picked.value = 8
        }
        Swag.require(source.value == 6)
        Swag.require(PostCopyCount == 1)
        Swag.require(DropCount == 1)
        Swag.require(DropTrace == 8)
    }
    Swag.require(DropCount == 2)
}

// Either call can produce the sole selected temporary. Its copy is dropped at scope exit.
#test
{
    for flag in [false, true]
    {
        resetHooks()
        g_pick = flag
        let original = flag ? 3 : 4
        scope
        {
            let picked = g_pick ? makeTracked(3) : makeTracked(4)
            Swag.require(picked.value == original + 10)
            Swag.require(PostCopyCount == 1)
            Swag.require(DropCount == 1 and DropTrace == original)
        }
        Swag.require(DropCount == 2 and DropTrace == original * 101 + 10)
    }
}

#[Swag.NoInline]
func pickPointed(pointer: *const Tracked, fresh: bool)->Tracked => fresh ? makeTracked(2) : pointer

// An arm that reads through a pointer copies the pointed value, which stays with its owner.
#test
{
    resetHooks()
    g_pick = false
    scope
    {
        var source = makeTracked(1)
        scope
        {
            let returned = pickPointed(ref source, false)
            Swag.require(returned.value == 11 and source.value == 1)
            Swag.require(PostCopyCount == 1)

            let pointer        = ref source
            let bound: Tracked = g_pick ? makeTracked(2) : pointer
            Swag.require(bound.value == 11 and source.value == 1)
            Swag.require(PostCopyCount == 2)
        }
        Swag.require(DropCount == 2)
    }
    Swag.require(DropCount == 3)
}
