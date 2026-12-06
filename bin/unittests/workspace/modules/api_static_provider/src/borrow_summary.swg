#global public

// Borrow summaries must cross the module boundary through the generated API
// ('Swag.BorrowSummary'): consumed by 'consumer_exe'.
var depBorrowGlobalInt:   s32 = 7
var depBorrowGlobalStash: maybe *s32

// Return summary: the result borrows the parameter.
func depBorrowPassthrough(p: *s32)->*s32
{
    return p
}

// Transitive return summary through a wrapper.
func depBorrowWrap(p: *s32)->*s32
{
    return depBorrowPassthrough(p)
}

// Stores summary: the parameter is kept beyond the call.
func depBorrowStash(p: *s32)
{
    depBorrowGlobalStash = p
}

// Globals are not exported in the generated API: read the stash through a function.
func depBorrowStashed()->maybe *s32
{
    return depBorrowGlobalStash
}

// No retention: the pointer is borrowed only for this call.
func depBorrowRead(p: *s32)->s32
{
    return deref p
}

// Every parameter carried by an aggregate contributes to the exported return summary.
struct DepBorrowPair
{
    public
    {
        first:  *s32
        second: *s32
    }
}

func depBorrowMakePair(first, second: *s32)->DepBorrowPair
{
    return DepBorrowPair{first, second}
}

// Pair summary: the item is stored into storage reachable from 'me'.
struct DepBorrowContainer
{
    public slot: maybe *s32
}

impl DepBorrowContainer
{
    mtd add(item: *s32)
    {
        .slot = item
    }
}

// A separately allocated carrier borrows its target without aliasing its storage.
struct DepBorrowCarrier
{
    public late target: *s32
}

func depBorrowCreateCarrier(target: *s32)->*DepBorrowCarrier
{
    var req: Swag.AllocatorRequest
    req.size = #sizeof(DepBorrowCarrier)
    Swag.getContext().allocator!.alloc(ref req)
    let carrier = cast(*DepBorrowCarrier, unwrap req.address)
    carrier.target = target
    return carrier
}

func depBorrowCreateCarrierWrapped(target: *s32)->*DepBorrowCarrier
{
    return depBorrowCreateCarrier(target)
}

// The release summary applies to the carrier allocation, never its borrowed target.
func depBorrowReleaseCarrier(carrier: *DepBorrowCarrier)
{
    var req: Swag.AllocatorRequest
    req.address = carrier
    req.size    = #sizeof(DepBorrowCarrier)
    Swag.getContext().allocator!.free(ref req)
}

// The spelling in this name must not hide the generated BorrowSummary attribute.
#[Swag.NoInline]
func depBorrowSummaryRead(value: *s32)->s32 => deref value

// Source annotations contribute facts; they cannot erase retention computed from the body.
#[Swag.NoInline, Swag.BorrowSummary(0, observesExternal: false)]
func depBorrowAnnotatedStash(value: *s32)
{
    depBorrowGlobalStash = value
}

var depBorrowObservedOwner: maybe *DepBorrowContainer

func depBorrowSetObservedOwner(owner: *DepBorrowContainer)
{
    depBorrowObservedOwner = owner
}

#[Swag.NoInline, Swag.BorrowSummary(0, observesExternal: false)]
func depBorrowAnnotatedObserve()
{
    let owner = depBorrowObservedOwner
    if owner
    {
        depBorrowGlobalStash = owner.slot
    }
}

// An older annotation that omits the external-observation promise stays conservative.
#[Swag.NoInline, Swag.BorrowSummary(0)]
func depBorrowLegacyObserver() {}

struct DepUafNode
{
    public padding: u64
    public data:    *s32
    public other:   *s32
}

var depUafGlobalOwned: maybe *s32

func depUafInitializeGlobalOwned()
{
    var request: Swag.AllocatorRequest
    request.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref request)
    depUafGlobalOwned    = cast(*s32, unwrap request.address)
    deref unwrap depUafGlobalOwned = 9
}

func depUafBorrowGlobalOwned()->*s32
{
    return unwrap depUafGlobalOwned
}

func depUafReleaseGlobalOwned()
{
    depUafInferredReleasePointer(unwrap depUafGlobalOwned)
    depUafGlobalOwned = null
}

func depUafReleaseAndRestoreGlobalOwned()
{
    let old = unwrap depUafGlobalOwned
    depUafInferredReleasePointer(old)
    depUafGlobalOwned = old
}

func depUafReleaseAndReturnBeforeResetGlobalOwned(returnBeforeReset: bool)
{
    depUafInferredReleasePointer(unwrap depUafGlobalOwned)
    if returnBeforeReset
    {
        return
    }
    depUafGlobalOwned = null
}

func depUafReleaseThenMaybeResetGlobalOwned(shouldReset: bool)
{
    depUafInferredReleasePointer(unwrap depUafGlobalOwned)
    if shouldReset
    {
        depUafReleaseGlobalOwned()
    }
}

struct DepUafResetError
{
    using base: Swag.BaseError
}

func depUafAlwaysFailForReset()->s32 fail
{
    fail DepUafResetError{}
}

func depUafReleaseTryBeforeResetGlobalOwned() fail
{
    depUafInferredReleasePointer(unwrap depUafGlobalOwned)
    discard try depUafAlwaysFailForReset()
    depUafGlobalOwned = null
}

func depUafReplaceAndReleaseGlobalOwned()
{
    depUafInferredReleasePointer(unwrap depUafGlobalOwned)

    var request: Swag.AllocatorRequest
    request.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref request)
    depUafGlobalOwned    = cast(*s32, unwrap request.address)
    deref unwrap depUafGlobalOwned = 12
}

func depUafReplaceThenReleaseGlobalOwned()
{
    var request: Swag.AllocatorRequest
    request.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref request)
    depUafGlobalOwned    = cast(*s32, unwrap request.address)
    deref unwrap depUafGlobalOwned = 12

    request         = {}
    request.address = unwrap depUafGlobalOwned
    request.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref request)
    depUafGlobalOwned = null
}

#[Swag.NoInline]
func depUafNoWriteCarrier(node: *DepUafNode)
{
    discard node
}

#[Swag.NoInline]
func depUafWriteDataCarrier(node: *DepUafNode)
{
    var replacement: Swag.AllocatorRequest
    replacement.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref replacement)
    node.data = cast(*s32, unwrap replacement.address)
}

#[Swag.NoInline]
func depUafWriteWholeCarrier(node: *DepUafNode, replacement: DepUafNode)
{
    deref node = replacement
}

#[Swag.BorrowSummary(0, freesFields: "0:64617461")]
func depUafReleaseField(node: *DepUafNode)
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}

func depUafInferredReleasePointer(pointer: *s32)
{
    var req: Swag.AllocatorRequest
    req.address = pointer
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}

func depUafInferredReleaseProjected(node: *DepUafNode)
{
    depUafInferredReleasePointer(node.data)
}

func depUafReadProjected(node: *DepUafNode)
{
    let pointer: *s32 = node.data
    discard pointer
}

func depUafInferredReadThenReleaseProjected(node: *DepUafNode)
{
    depUafReadProjected(node)
    depUafInferredReleaseProjected(node)
}

func depUafInferredReadThenReleaseProjectedWrapper(node: *DepUafNode)
{
    depUafInferredReadThenReleaseProjected(node)
}

func depUafInferredReadFirstThenReleaseSecond(left: *DepUafNode, right: *DepUafNode)
{
    depUafReadProjected(left)
    depUafInferredReleaseProjected(right)
}

func depUafInferredReleaseProjectedAlias(node: *DepUafNode)
{
    let pointer: *s32 = node.data
    depUafInferredReleasePointer(pointer)
}

func depUafInferredReleaseProjectedAliasChain(node: *DepUafNode)
{
    let pointer:       *s32 = node.data
    let secondPointer: *s32 = pointer
    depUafInferredReleasePointer(secondPointer)
}

func depUafInferredReleaseProjectedWrapper(node: *DepUafNode)
{
    depUafInferredReleaseProjected(node)
}

func depUafInferredReleaseProjectedSecond(left: *DepUafNode, right: *DepUafNode)
{
    discard left
    depUafInferredReleasePointer(right.data)
}

func depUafInferredReleaseOther(node: *DepUafNode)
{
    depUafInferredReleasePointer(node.other)
}

#[Swag.NoInline]
func depUafWriteDataThenReleaseOther(node: *DepUafNode)
{
    depUafWriteDataCarrier(node)
    depUafInferredReleaseOther(node)
}

func depUafInferredReleaseField(node: *DepUafNode)
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}

func depUafInferredAliasReleaseField(node: *DepUafNode)
{
    let data: *s32 = node.data
    var req:  Swag.AllocatorRequest
    req.address = data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}

func depUafInferredReleaseWrapper(node: *DepUafNode)
{
    depUafInferredReleaseField(node)
}

func depUafInferredReplaceWrapper(node: *DepUafNode)
{
    depUafReplaceField(node)
}

func depUafInferredReplaceField(node: *DepUafNode)
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
    var replacement: Swag.AllocatorRequest
    replacement.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref replacement)
    node.data = cast(*s32, unwrap replacement.address)
}

func depUafRefillField(node: *DepUafNode)
{
    var replacement: Swag.AllocatorRequest
    replacement.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref replacement)
    node.data = cast(*s32, unwrap replacement.address)
}

func depUafInferredReleaseThenRefill(node: *DepUafNode)
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
    depUafRefillField(node)
}

func depUafInferredRefillThenRelease(node: *DepUafNode)
{
    depUafRefillField(node)
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}

func depUafInferredRefillThenReleaseWrapper(node: *DepUafNode)
{
    depUafInferredRefillThenRelease(node)
}

func depUafInferredReleaseThenCallback(node: *DepUafNode, refill: func(*DepUafNode))
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
    refill(node)
}

#[Swag.BorrowSummary(0, freesFields: "0:64617461", resetsFields: "0:64617461")]
func depUafReplaceField(node: *DepUafNode)
{
    var req: Swag.AllocatorRequest
    req.address = node.data
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
    var replacement: Swag.AllocatorRequest
    replacement.size = #sizeof(s32)
    Swag.getContext().allocator!.alloc(ref replacement)
    node.data = cast(*s32, unwrap replacement.address)
}

func depUafInferredReplaceWrapper2(node: *DepUafNode)
{
    depUafInferredReplaceWrapper(node)
}

func depUafInferredReleaseWrapper2(node: *DepUafNode)
{
    depUafInferredReleaseWrapper(node)
}

func depUafInferredReleaseSecond(left: *DepUafNode, right: *DepUafNode)
{
    discard left
    depUafInferredReleaseField(right)
}

#[Swag.BorrowSummary(0, freesIndirect: 1)]
func depUafReleaseIndirect(pointer: **s32)
{
    var req: Swag.AllocatorRequest
    req.address = deref pointer
    req.size    = #sizeof(s32)
    Swag.getContext().allocator!.free(ref req)
}
