#global private

using Swag
using Corpus

// -----------------------------------------------------------------------------
// CWE-562 - Return of stack variable address
//
// A view of frame storage leaves the frame. The caller then reads recycled stack.
//
// Swag: this is the one place where the language is at its strongest. The rule is part of the
// language - no attribute and no build configuration turns it off - it needs no annotation,
// and it holds through returns, globals, caller-visible pointers, closures, interfaces, and
// across opaque calls in both directions. Every case below is rejected in every build.
// -----------------------------------------------------------------------------

var globalValue:  s32
var globalBuffer: [4] u8
var globalStash:  maybe *s32

// --- Faults ---

func returnAddressOfLocal()->*s32
{
    var value: s32
    return ref value     // swc-expected-error {{sanity_err_borrow_escape}}
}

// A copy on the way out changes nothing.
func returnAddressThroughCopy()->*s32
{
    var value: s32
    var pointer = ref value
    return pointer     // swc-expected-error {{sanity_err_borrow_escape}}
}

// A slice of a local array is a view of the frame just as much as a pointer is.
func returnSliceOfLocal()->[..] const u8
{
    var buffer: [4] u8
    return cast([..] const u8, buffer)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// The view leaves through a caller-visible pointer instead of the return value.
func storeAddressThroughParameter(out: *maybe *s32)
{
    var value: s32
    deref out = ref value     // swc-expected-error {{sanity_err_borrow_escape}}
}

// The view leaves into a global.
func storeAddressInGlobal()
{
    var value: s32
    globalStash = ref value     // swc-expected-error {{sanity_err_borrow_escape}}
}

// A closure that captures by address, and itself escapes, carries the frame with it.
func returnClosureOverLocal()->(func||()->s32)
{
    var value = 42_s32
    let captured: func||()->s32 = func|ref value|()->s32 { return value }
    return captured     // swc-expected-error {{sanity_err_borrow_escape}}
}

// An interface built from a local is a view of that local.
interface IValue { mtd read()->s32 }
struct Holder { value: s32 }
impl IValue for Holder { mtd read()->s32 => .value }

func returnInterfaceOverLocal()->IValue
{
    var holder = Holder{value: 42}
    return cast(IValue, ref holder)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// The borrow leaves through a chain of opaque calls: the summary of each one is inferred and
// composed, so a wrapper level does not hide it.
func passthrough(pointer: *s32)->*s32
{
    return pointer
}

func wrapper(pointer: *s32)->*s32
{
    return passthrough(pointer)
}

func returnThroughCallChain()->*s32
{
    var value: s32
    return wrapper(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// The view outlives its source without leaving the function: an inner scope dies first.
func escapeInnerScope()->s32
{
    var pointer: maybe *s32
    scope
    {
        var value = 42_s32
        pointer = ref value     // swc-expected-error {{sanity_err_borrow_scope_escape}}
    }

    return deref unwrap pointer
}

// The callee KEEPS the borrow rather than returning it. The summary records that, and the
// call site is judged against what was really passed in.
func stash(pointer: *s32)
{
    globalStash = pointer     // legal here: 'pointer' is caller-owned, judged at call sites
}

func handOverLocalToKeeper()
{
    var value: s32
    stash(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// A container that outlives what it stores. Storing one parameter into storage reachable from
// another is summarized as a pair, and reaching in through the container's own heap buffer
// counts: this is the shape that fills a collection of views from a per-iteration owner.
struct ViewBag
{
    slots: maybe [*] maybe *s32
    count: u64
}

impl ViewBag
{
    mtd opDrop()
    {
        if .slots != null
        {
            heapFree(cast(*void, .slots), 4 * 8)
        }
        .slots = null
    }

    mtd add(pointer: *s32)
    {
        if .slots == null
        {
            .slots = cast([*] maybe *s32, heapAlloc(4 * 8))
        }
        .slots[.count] = pointer
        .count         += 1
    }
}

func fillBagFromInnerScope()
{
    var bag: ViewBag
    for turn in 2
    {
        var value = cast(s32, turn)
        bag.add(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

// The runtime's own storage counts as well: 'Swag.setContext' installs a POINTER to what it
// is given, so handing it a frame local and leaving would leave every later 'getContext'
// reading recycled stack.
func installLocalContext()
{
    var replacement = deref Swag.getContext()
    Swag.setContext(ref replacement)     // swc-expected-error {{sanity_err_context_escape}}
}

// --- Sound ---

func returnAddressOfGlobal()->*s32
{
    return ref globalValue
}

func returnSliceOfGlobal()->[..] const u8
{
    return cast([..] const u8, globalBuffer)
}

// A pointer received as a parameter is caller-owned, and passing it on is fine.
func returnParameter(pointer: *s32)->*s32
{
    return wrapper(pointer)
}

#test
{
    Swag.require(returnAddressOfGlobal() == ref globalValue)
    Swag.require(returnSliceOfGlobal().count == 4)
    Swag.require(returnParameter(ref globalValue) == ref globalValue)
}
