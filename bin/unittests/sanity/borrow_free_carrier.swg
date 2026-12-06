#global private
using Swag

#[Swag.NoInline]
func allocate(size: u64)->*void
{
    var req: AllocatorRequest
    req.size = size
    Swag.getContext().allocator!.alloc(ref req)
    return unwrap req.address
}

#[Swag.NoInline]
func release(ptr: *void, size: u64)
{
    var req: AllocatorRequest
    req.address = ptr
    req.size    = size
    Swag.getContext().allocator!.free(ref req)
}

struct Carrier { late target: *s32 }
struct DualCarrier
{
    late target: *s32
    late owned:  *s32
}

#[Swag.NoInline]
func create(target: *s32)->*Carrier
{
    let carrier = cast(*Carrier, allocate(#sizeof(Carrier)))
    carrier.target = target
    return carrier
}

#[Swag.NoInline]
func createDual(target: *s32)->*DualCarrier
{
    let carrier = cast(*DualCarrier, allocate(#sizeof(DualCarrier)))
    carrier.target = target
    carrier.owned  = cast(*s32, allocate(#sizeof(s32)))
    return carrier
}

#[Swag.NoInline]
func createWrapped(target: *s32)->*Carrier
{
    return create(target)
}

#[Swag.NoInline]
func identity(target: *s32)->*s32
{
    return target
}

#[Swag.NoInline]
func identityWrapped(target: *s32)->*s32
{
    return identity(target)
}

#[Swag.NoInline]
func nullableIdentity(target: *s32)->maybe *s32 => target

#[Swag.NoInline]
func identityComposed(target: *s32)->*s32 => identity(identityWrapped(target))

#[Swag.NoInline]
func identityBound(target: *s32)->*s32
{
    let borrowed = identityWrapped(target)
    return identity(borrowed)
}

#[Swag.NoInline]
func releaseComposed(target: *s32) { release(identity(target), #sizeof(s32)) }

#[Swag.NoInline]
func createComposed(target: *s32)->*Carrier => createWrapped(identity(target))

#[Swag.NoInline]
func carrierIdentity(carrier: *Carrier)->*Carrier => carrier

#[Swag.NoInline]
func createThroughIdentity(target: *s32)->*Carrier => carrierIdentity(createWrapped(target))

#[Swag.NoInline]
func independent(_: *s32)->*s32 => cast(*s32, allocate(#sizeof(s32)))

#[Swag.NoInline]
func independentComposed(target: *s32)->*s32 => identity(independent(target))

var stash:       maybe *s32
var stableValue: s32

#[Swag.NoInline]
func storeInFreshCarrier(target: *s32, value: *s32)
{
    let carrier = carrierIdentity(create(target))
    carrier.target = value
    release(carrier, #sizeof(Carrier))
}

#[Swag.NoInline]
func storeComposed(target: *s32) { stash = identity(identity(target)) }

func rejectStoreComposedParameter()
{
    var value: s32
    storeComposed(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

struct Owner { data: maybe [*] s32 }
impl Owner
{
    mtd opDrop()
    {
        if .data
        {
            release(.data, #sizeof(s32))
        }
    }

    #[Swag.NoInline]
    mtd const view()->*s32 => cast(*s32, unwrap .data)

    #[Swag.NoInline]
    mtd const forwardedView()->*s32 => identity(.view())

    #[Swag.NoInline]
    mtd clearThroughView()
    {
        release(identity(.view()), #sizeof(s32))
        .data = null
    }
}

func rejectReadAfterComposedPayloadRelease(owner: *Owner)->s32
{
    let view = owner.forwardedView()
    owner.clearThroughView()     // swc-expected-error {{sanity_err_borrow_invalidated}}
    return deref view
}

func rejectEscapeComposedParameter()->*s32
{
    var value: s32
    return identityComposed(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

func rejectReleaseBoundParameter()
{
    var value: s32
    release(identityBound(ref value), #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectComposedRelease()
{
    var value: s32
    releaseComposed(ref value)     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectEscapeComposedCarrier()->*Carrier
{
    var value: s32
    return createComposed(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}

#test
{
    var value: s32 = 31
    release(createComposed(ref value), #sizeof(Carrier))
    release(createThroughIdentity(ref value), #sizeof(Carrier))
    release(independentComposed(ref value), #sizeof(s32))
    storeInFreshCarrier(ref stableValue, ref value)
    Swag.require(value == 31)

    var owner = Owner{data: cast([*] s32, allocate(#sizeof(s32)))}
    owner.data![0] = 17
    let before = deref owner.forwardedView()
    owner.clearThroughView()
    Swag.require(before == 17 and not owner.data)
}

// Releasing the allocation does not release the local its field references.
#test
{
    var value: s32 = 42
    let carrier    = create(ref value)
    Swag.require(deref carrier.target == 42)
    release(carrier, #sizeof(Carrier))
    Swag.require(value == 42)
}

#test
{
    var value: s32 = 17
    let carrier    = createWrapped(ref value)
    Swag.require(deref carrier.target == 17)
    release(carrier, #sizeof(Carrier))
    Swag.require(value == 17)
}

// The same distinction applies before any factory summary is involved.
#test
{
    var value: s32 = 9
    let carrier    = cast(*Carrier, allocate(#sizeof(Carrier)))
    carrier.target = ref value
    release(carrier, #sizeof(Carrier))
    Swag.require(value == 9)
}

// A real alias still cannot be freed, including through a chain of wrappers.
func rejectReleaseAlias()
{
    var value: s32
    let borrowed = identityWrapped(ref value)
    release(borrowed, #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectReleaseNestedAlias()
{
    var value: s32
    release(identity(ref value), #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectReleaseDeepNestedAlias()
{
    var value: s32
    release(identity(identityWrapped(ref value)), #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectReleaseAssertedNestedAlias()
{
    var value: s32
    release(unwrap nullableIdentity(ref value), #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectEscapeNestedAlias()->*s32
{
    var value: s32
    return identity(identityWrapped(ref value))     // swc-expected-error {{sanity_err_borrow_escape}}
}

// A nested factory still returns a separate allocation, not the borrowed target.
#test
{
    var value: s32 = 23
    release(createWrapped(identity(ref value)), #sizeof(Carrier))
    Swag.require(value == 23)
}

func rejectReleaseCarrierTarget()
{
    var value: s32
    let carrier = cast(*Carrier, allocate(#sizeof(Carrier)))
    carrier.target = ref value
    release(carrier.target, #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
}

func rejectReleaseReturnedCarrierTarget()
{
    var value: s32
    let carrier = create(ref value)
    release(carrier.target, #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
    release(carrier, #sizeof(Carrier))
}

func rejectReleaseWrappedCarrierTarget()
{
    var value: s32
    let carrier = createWrapped(ref value)
    release(carrier.target, #sizeof(s32))     // swc-expected-error {{sanity_err_free_borrowed}}
    release(carrier, #sizeof(Carrier))
}

// A separate allocation in the same returned carrier remains releasable.
#test
{
    var value: s32 = 57
    let carrier    = createDual(ref value)
    release(carrier.owned, #sizeof(s32))
    release(carrier, #sizeof(DualCarrier))
    Swag.require(value == 57)
}

// Separate allocation changes the release rule, but keeps the lifetime dependency.
func rejectEscapingCarrier()->*Carrier
{
    var value: s32
    return createWrapped(ref value)     // swc-expected-error {{sanity_err_borrow_escape}}
}
