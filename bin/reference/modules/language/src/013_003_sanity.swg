#global private

/**
# Static Sanity Checks

Where '#[Swag.Safety]' adds **runtime** guards that panic on invalid operations,
'#[Swag.Sanity]' controls the **static** checks: analyses that run at compile time
and report errors before the program ever runs. They reuse the same 'SafetyWhat'
flags, cost nothing at runtime, and can be toggled at the same granularity levels —
module, function, or file.

You can also configure them globally from the build configuration with
'buildCfg.sanityGuards'.
*/

/**
> NOTE:
> Sanity checks are enabled by default in every build configuration. This differs
> from runtime safety, which is disabled in 'release' for performance: the static
> checks stay on in 'release' since they are free.
*/

/**
# Proven Runtime Faults

The compiler proves some runtime faults statically and reports them as errors
instead of letting the (guaranteed) panic or crash happen at runtime: division by
a value proven to be zero ('.Math'), proven integer overflow ('.Overflow'),
dereferencing or calling a pointer proven to be null ('.Null'), and indexing a
stack array with a provably out-of-range constant ('.BoundCheck') — free coverage
in 'release', where the runtime guard is off.
*/
#test
{
    var d = 0
    var a = 10
    discard a, d

    // var x = a / d  // Uncomment: error, division by zero (proven)

    var arr: [4] s32
    var i = 5
    arr[0] = i

    // let y = arr[i]  // Uncomment: error, out-of-bounds access (proven)
}

/**
> NOTE:
> A view that borrows function-local storage — the address of a local, a slice of a
> local array, a 'string' of a local 'Core.String' — is governed by the **borrow rules**,
> which are part of the language rather than of this layer: no attribute and no build
> configuration turns them off. See the 'Borrowing' section.
*/
var sanityGlobalValue: s32

func sanityGlobalAddress()->*s32
{
    // var v: s32
    // return ref v  // Uncomment: error, the view outlives 'v' (a language rule)
    return ref sanityGlobalValue     // A global outlives the call
}

/**
# Use After Free and Double Free

Every allocation flows through the 'Swag.IAllocator' interface, whose methods make
the operation structural: the analysis infers which functions FREE what their
parameters point to (a 'frees' summary, chained through wrappers and across modules
like the other summaries). Dereferencing a pointer after it was provably freed — or
freeing it twice — is a compile-time error ('.Lifecycle').

The proof follows the pointer where a program actually puts it: a parameter, an
element of a local table, a field of a local, a field of an object on the heap, or a
copy into another local all carry the release,
and a release still holds on the other side of an ordinary call, because nothing can
reassign a local whose address the function never hands over. Handing that address to
a callee ends the proof, and so does releasing on one path only — both are misses,
never false positives. Reassigning the pointer makes it valid again.

Returning a released pointer is the same error as returning the address of a
local, on the other kind of storage: the value is dead as it crosses the return,
and the caller has no way to know.
*/

/**
# Allocation Leaks

The '.Lifecycle' proof does not establish that every allocated block is eventually
released. A custom 'Swag.IAllocator' may use an arena or temporary storage where
individual frees are not required. Allocator leak reports can show outstanding blocks
at runtime, but they are diagnostic instrumentation rather than a compile-time guarantee:
the 'Swag.AllocatorDiagnostics' capability is enabled by default in 'devmode' and absent
in 'release'.
*/
#test
{
    func exampleAlloc(size: u64)->maybe *void
    {
        var req: Swag.AllocatorRequest
        req.size = size
        let allocItf = unwrap Swag.getContext().allocator
        allocItf.alloc(ref req)
        return req.address
    }

    func exampleFree(ptr: maybe *void, size: u64)
    {
        var req: Swag.AllocatorRequest
        req.address = ptr
        req.size    = size
        let allocItf = unwrap Swag.getContext().allocator
        allocItf.free(ref req)
    }

    let p    = cast(*s32, unwrap exampleAlloc(4))
    let same = p
    deref p = 1
    exampleFree(p, 4)

    // let x = deref p       // Uncomment: error, use of a freed pointer (proven)
    // let y = deref same    // Uncomment: error, the copy names the same block (proven)
    // exampleFree(p, 4)    // Uncomment: error, the pointer is freed twice (proven)
    discard same
}

/**
# Use of Moved-From Values

The '.Lifecycle' sanity check rejects a proven read from a local abandoned by '#move'
or '#relocate' and not reset. It also rejects a write through a pointer into that local
when the pointer predates the move, including a self-pointer copied inside the moved value.
Direct reassignment and a fresh pointer can reinitialize the source; an 'opPostMove' hook
can rebind a self-pointer to the destination.

The proof follows known frame addresses within a function. A call can reinitialize
storage, so moved-from facts do not survive an ordinary call. The '.Lifecycle' runtime
**safety** guard additionally poisons abandoned storage with '0xDD'; this exposes stale
reads that the static check cannot prove, but does not catch a stale pointer's write.
*/
#test
{
    struct Item
    {
        x: s32
    }

    var a = Item{x: 1}
    var b = #move a
    Swag.require(b.x == 1)

    // Swag.assert(a.x == 1)  // Uncomment: error, use of moved-from value
    a = Item{x: 2}
    Swag.require(a.x == 2)     // Reassigning makes it readable again
}

/**
# Requiring a Proof

A runtime guard that the compiler cannot prove away is checked in 'devmode' and
simply absent in 'release'. '#[Swag.Proven]' removes that difference for one
function: the named 'SafetyWhat' checks are turned on for it in every build
configuration, and the function is **rejected** when one of them is still in its
generated code. A function that compiles carries no guard of those classes, and
pays nothing for them.

A check disappears when the program makes it unnecessary: a counter that stays
inside a fixed array, or a test written before the operation.

Written after '#global', or on a namespace, an 'impl' or a struct, the attribute
applies to every function the file or the scope declares, so a file can require a
class proven throughout. Turning that class off with '#[Swag.Safety]' inside the
scope is an error, as it is inside one function.
*/
#[Swag.Proven(.BoundCheck)]
func sanityProvenSum(values: [4] s32)->s32
{
    var total = 0
    for i in 4
    {
        total += values[i]     // 'i' is in range by construction
    }

    return total
}

#[Swag.Proven(.BoundCheck)]
func sanityProvenRead(values: [..] const s32, index: u64)->s32
{
    if index >= values.count
    {
        return 0
    }

    // return values[index + 1]  // Uncomment: error, cannot prove the 'bound-check' check
    return values[index]     // The test above decides this one
}

#test
{
    let values = [1, 2, 3, 4]
    Swag.require(sanityProvenSum(values) == 10)
    Swag.require(sanityProvenRead(values, 1) == 2)
    Swag.require(sanityProvenRead(values, 7) == 0)
}

/**
> NOTE:
> The requirement covers the code generated for the function itself, inlined calls
> included. A function it calls without inlining states its own requirement. To
> make the verdict the same in every configuration, a proven function is always
> compiled with full optimization. A '#[Swag.Safety(what, false)]' that turns a
> proven class off inside the function, or on it, is an error: the check would
> vanish without a proof.
*/

/**
# Opting Out

Like safety, sanity can be disabled per scope with the attribute. Disabling
'.Lifecycle' turns off the analyses above that prove a lifetime fault — the
use-after-free, double-free and use-after-move proofs. It does **not** reach the
borrow rules: those are language rules and stay on.
*/
var sanityOptedOutValue: s32

#[Swag.Sanity(.Lifecycle, false), Swag.Sanity(.Memory, false)]
func sanityOptedOut()->*s32
{
    // A frame borrow would still be rejected here: what the attribute switches off is
    // the proof machinery, not the rule.
    return ref sanityOptedOutValue
}

/**
# The '#sanity' Intrinsic

'#sanity(...)' evaluates, at compile time, whether a given static check is active
at this point — the build-config default combined with the 'Swag.Sanity' overrides
in scope. It mirrors '#safety(...)', which queries the runtime safety flags.
*/
#[Swag.Sanity(.Lifecycle, false)]
#test
{
    #assert(#sanity(Swag.SafetyWhat.Lifecycle) == false)
}
