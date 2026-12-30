#global private
#global #[Swag.Safety(.ValueBorrow, true)]

// Dynamic counterparts of ziglang/zig#5973 and the previous static borrow regressions.
struct Thing { value, padding1, padding2: u64 }
struct State { thing: Thing, other: Thing }

func mustReject(action: func||())
{
    let caught = Swag.catchPanic(action)
    Swag.assert(caught.raised)
    Swag.assert(isBorrowReport(caught.message()))
}

#[Swag.NoInline]
func inner(state: *State, thing: Thing)->u64
{
    state.thing.value = 0
    return thing.value
}

// Zig's mutable parent aliases its by-value field. The store must not run.
#test
{
    var state: State = State{thing: Thing{value: 10}}
    mustReject(func|ref state|() { discard inner(ref state, state.thing) })
    Swag.require(state.thing.value == 10)
    Swag.require(inner(ref state, #copy state.thing) == 10)
    Swag.require(state.thing.value == 0)
}

var globalThing: Thing
#[Swag.NoInline]
func changeGlobal(thing: Thing)->u64
{
    globalThing.value = 0
    return thing.value
}

#test
{
    globalThing.value = 19
    mustReject(func() { discard changeGlobal(globalThing) })
    Swag.require(globalThing.value == 19)
    Swag.require(changeGlobal(#copy globalThing) == 19)
}

#[Swag.NoInline]
func restoreAfterWrite(thing: Thing, destination: *Thing)->u64
{
    let before = destination.value
    destination.value = 0
    destination.value = before
    return thing.value
}

// An entry/exit checksum would miss this transient mutation.
#test
{
    var thing: Thing = Thing{value: 23}
    mustReject(func|ref thing|() { discard restoreAfterWrite(thing, ref thing) })
    Swag.require(thing.value == 23)
}

struct SelfReferential { value, padding: u64, target: maybe *SelfReferential }
#[Swag.NoInline]
func mutateSelf(value: SelfReferential)->u64
{
    value.target!.value = 0
    return value.value
}

#test
{
    var value: SelfReferential = SelfReferential{value: 29}
    value.target = ref value
    mustReject(func|ref value|() { discard mutateSelf(value) })
    Swag.require(value.value == 29)
    // A shallow copy points back to the original, which is now outside the borrow.
    Swag.require(mutateSelf(#copy value) == 29)
    Swag.require(value.value == 0)
}

#[Swag.NoInline]
func throughCallback(value: Thing, callback: func||())->u64
{
    callback()
    return value.value
}

#test
{
    var value: Thing = Thing{value: 31}
    mustReject(func|ref value|() {
        discard throughCallback(value, func|ref value|() { value.value = 0 })
    })
    Swag.require(value.value == 31)
    var other: Thing
    Swag.require(throughCallback(value, func|ref other|() { other.value = 37 }) == 31)
    Swag.require(other.value == 37)
}

#[Swag.Inline]
func inlineMutation(value: Thing, destination: *Thing)->u64
{
    destination.value = 0
    return value.value
}

#test
{
    var value: Thing = Thing{value: 41}
    mustReject(func|ref value|() { discard inlineMutation(value, ref value) })
    Swag.require(value.value == 41)
    Swag.require(inlineMutation(#copy value, ref value) == 41)
}

#[Swag.NoInline]
func erasedMutation(value: Thing, address: u64)->u64
{
    deref cast(*u64, address) = 0
    return value.value
}

#test
{
    var value: Thing = Thing{value: 43}
    mustReject(func|ref value|() { discard erasedMutation(value, cast(u64, ref value.value)) })
    Swag.require(value.value == 43)
}

#[Swag.NoInline]
func byteMutation(value: Thing, destination: *void, operation: u32)->u64
{
    var source: Thing
    switch operation
    {
    case 0: Swag.memset(destination, 0, #sizeof(Thing))
    case 1: Swag.memcpy(destination, ref source, #sizeof(Thing))
    case 2: Swag.memmove(destination, ref source, #sizeof(Thing))
    case 3: discard Swag.atomicExchange(cast(*u64, destination), 0)
    case 4: Swag.atomicStore(cast(*u64, destination), 0)
    }
    return value.value
}

#test
{
    for operation in 5_u32
    {
        var value: Thing = Thing{value: 47}
        mustReject(func|ref value, operation|() { discard byteMutation(value, ref value, operation) })
        Swag.require(value.value == 47)
        var other: Thing
        Swag.require(byteMutation(value, ref other, operation) == 47)
    }
}

#[Swag.NoInline]
func laterArgument(destination: *Thing)->u64
{
    destination.value = 0
    return 1
}
#[Swag.NoInline]
func readBeside(value: Thing, other: u64)->u64 => value.value + other

// The borrow starts before a later argument executes.
#test
{
    var value: Thing = Thing{value: 53}
    mustReject(func|ref value|() { discard readBeside(value, laterArgument(ref value)) })
    Swag.require(value.value == 53)
    Swag.require(readBeside(#copy value, laterArgument(ref value)) == 54)
}

// Disjoint fields of one parent are not overlapping storage.
#test
{
    var state: State = State{thing: Thing{value: 59}, other: Thing{value: 61}}
    Swag.require(inner(ref state, state.other) == 61)
    state.other.value = 67
    Swag.require(state.thing.value == 0 and state.other.value == 67)
}

#[Swag.NoInline]
func nestedCatch(value: Thing, destination: *Thing)->u64
{
    let innerPanic = Swag.catchPanic(func() { Swag.panic("inner", #curlocation) })
    Swag.assert(innerPanic.raised)
    destination.value = 0
    return value.value
}

// Catching an inner panic must preserve the outer call's live borrow.
#test
{
    var value: Thing = Thing{value: 71}
    mustReject(func|ref value|() { discard nestedCatch(value, ref value) })
    Swag.require(value.value == 71)
    value.value = 73
    Swag.require(value.value == 73)
}

// Repeated nonlocal exits must leave neither stale stack records nor a held registry lock.
#test
{
    for _ in 32
    {
        var value: Thing = Thing{value: 79}
        mustReject(func|ref value|() { discard restoreAfterWrite(value, ref value) })
        value.value = 83
        Swag.require(value.value == 83)
    }
}

struct PublishedCopy { first, second, third: u64 }
var publishedCopy: maybe *PublishedCopy
impl PublishedCopy
{
    mtd opPostCopy() { publishedCopy = me }
}
#[Swag.NoInline]
func mutatePublished(value: PublishedCopy)->u64
{
    publishedCopy!.first = 0
    return value.first
}

// A copy is independent storage, but its hook can publish a new alias to that storage.
#test
{
    var value: PublishedCopy = PublishedCopy{first: 89}
    mustReject(func|ref value|() { discard mutatePublished(#copy value) })
    Swag.require(value.first == 89)
    publishedCopy = null
}

struct NestedPublished { field: PublishedCopy }
impl NestedPublished
{
    mtd opPostCopy() { .field.second += 1 }
}
#[Swag.NoInline]
func mutatePublishedField(value: NestedPublished)->u64
{
    publishedCopy!.first = 0
    return value.field.first
}
#test
{
    var value: NestedPublished = NestedPublished{field: PublishedCopy{first: 97}}
    mustReject(func|ref value|() { discard mutatePublishedField(#copy value) })
    Swag.require(value.field.first == 97)
    publishedCopy = null
}

struct SideEffectCopy { value: u64 }
impl SideEffectCopy
{
    mtd opPostCopy() { globalThing.value = 0 }
}
#[Swag.NoInline]
func readBesideCopy(value: Thing, other: SideEffectCopy)->u64 => value.value + other.value
struct NestedCopy { field: SideEffectCopy }
#[Swag.NoInline]
func readBesideNestedCopy(value: Thing, other: NestedCopy)->u64 => value.value + other.field.value

#test
{
    globalThing.value = 101
    var other: SideEffectCopy
    mustReject(func|ref other|() { discard readBesideCopy(globalThing, #copy other) })
    Swag.require(globalThing.value == 101)
    var nested: NestedCopy
    mustReject(func|ref nested|() { discard readBesideNestedCopy(globalThing, #copy nested) })
    Swag.require(globalThing.value == 101)
}

struct Carrier { target: *Thing }
#[Swag.NoInline]
func writeCarrier(value: Thing, carrier: Carrier)->u64
{
    let target = carrier.target
    target.value = 0
    return value.value
}
#test
{
    var value:   Thing   = Thing{value: 103}
    let carrier: Carrier = Carrier{target: ref value}
    mustReject(func|ref value, carrier|() { discard writeCarrier(value, #copy carrier) })
    Swag.require(value.value == 103)
}

#[Swag.NoInline]
func mutateBox(value: Thing, boxed: any)->u64
{
    let target = assume cast(*u64, boxed)
    deref target = 0
    return value.value
}
#test
{
    var value: Thing = Thing{value: 107}
    mustReject(func|ref value|() { discard mutateBox(value, value.value) })
    Swag.require(value.value == 107)
    let observed = mutateBox(value, #copy value.value)
    Swag.require(observed == 107 and value.value == 107)
}

#[Swag.NoInline]
func lifecycleMutation(value: Thing, target: *Thing, operation: u32)->u64
{
    switch operation
    {
    case 0: Swag.init(target)
    case 1: Swag.init(target)(Thing{value: 0})
    case 2: Swag.drop(target)
    }
    return value.value
}
#test
{
    for operation in 3_u32
    {
        var value: Thing = Thing{value: 109}
        mustReject(func|ref value, operation|() { discard lifecycleMutation(value, ref value, operation) })
        Swag.require(value.value == 109)
    }
}

#[Swag.NoInline]
func growInPlace(value: Thing, request: *Swag.AllocatorRequest)->u64
{
    let allocator = unwrap Swag.getContext().allocator
    allocator.realloc(request)
    return value.value
}

// Capacity growth that keeps the borrowed bytes alive is valid and needs no copy.
#test
{
    let allocator = unwrap Swag.getContext().allocator
    var request: Swag.AllocatorRequest
    request.size = #sizeof(Thing)
    allocator.alloc(ref request)
    let address = unwrap request.address
    defer allocator.free(ref request)
    let value = cast(*Thing, address)
    Swag.init(value)
    value.value = 127
    // The host allocator exposes no spare capacity in padded JIT builds.
    // Native allocation rounds this block up, so its growth stays in place.
    request.size = Swag.jit() ? #sizeof(Thing) : 32
    let observed = growInPlace(deref value, ref request)
    Swag.require(observed == 127 and request.address == address)
}

// The call-site borrow must survive lowering inside a requirement condition.
#test
{
    var value: Thing = Thing{value: 131}
    mustReject(func|ref value|() { Swag.require(readBeside(value, laterArgument(ref value)) == 132) })
    Swag.require(value.value == 131)
}

#[Swag.Inline]
func inlineReadBeside(value: Thing, other: u64)->u64 => value.value + other
#test
{
    var value: Thing = Thing{value: 137}
    mustReject(func|ref value|() { discard inlineReadBeside(value, laterArgument(ref value)) })
    Swag.require(value.value == 137)
}

#[Swag.Safety(.ValueBorrow, false), Swag.NoInline]
func locallyCheckedWrite(target: *Thing)
{
    #[Swag.Safety(.ValueBorrow, true)]
    target.value = 0
}
#[Swag.NoInline]
func useLocallyCheckedWrite(value: Thing, target: *Thing)->u64
{
    locallyCheckedWrite(target)
    return value.value
}
#test
{
    var value: Thing = Thing{value: 139}
    mustReject(func|ref value|() { discard useLocallyCheckedWrite(value, ref value) })
    Swag.require(value.value == 139)
}

#[Swag.NoInline]
func exchangeIfEqual(value: Thing, target: *Thing, expected: u64)->u64
{
    discard Swag.atomicCompareExchange(ref target.value, expected, 0)
    return value.value
}
#test
{
    var value: Thing = Thing{value: 149}
    let observed     = exchangeIfEqual(value, ref value, 0)
    Swag.require(observed == 149 and value.value == 149)
    mustReject(func|ref value|() { discard exchangeIfEqual(value, ref value, 149) })
    Swag.require(value.value == 149)
}

#[Swag.NoInline]
func assignFields(value: Thing, target: *Thing)->u64
{
    destructure (target.value, target.padding1) = (0_u64, 0_u64)
    return value.value
}
#test
{
    var value: Thing = Thing{value: 151}
    mustReject(func|ref value|() { discard assignFields(value, ref value) })
    Swag.require(value.value == 151)
}

#[Swag.NoInline]
func moveFrom(value: Thing, target: *Thing)->u64
{
    let moved = #move deref target
    return value.value + moved.value
}
#test
{
    var value: Thing = Thing{value: 157}
    mustReject(func|ref value|() { discard moveFrom(value, ref value) })
    Swag.require(value.value == 157)
}

#[Swag.NoInline]
func variadicMutation(target: *Thing, values: ...)->u64
{
    target.value = 0
    return (assume cast(Thing, values[0])).value
}
#test
{
    var value: Thing = Thing{value: 163}
    mustReject(func|ref value|() { discard variadicMutation(ref value, value) })
    Swag.require(value.value == 163)
    let observed = variadicMutation(ref value, #copy value)
    Swag.require(observed == 163 and value.value == 0)
}

#[Swag.NoInline]
func initializeRange(value: Thing, target: [*] Thing, count: u64)->u64
{
    Swag.init(target, count)
    return value.value
}
#test
{
    var values: [3] Thing
    values[1].value = 167
    let unchanged = initializeRange(values[1], ref values[0], 0)
    Swag.require(unchanged == 167)
    mustReject(func|ref values|() { discard initializeRange(values[1], ref values[0], 3) })
    // Multiplying this count by sizeof(Thing) wraps to zero without a guarded extent.
    mustReject(func|ref values|() { discard initializeRange(values[1], ref values[0], 1_u64 << 61) })
    Swag.require(values[1].value == 167)
}

struct IndexedReader { bias: u64 }
impl IndexedReader
{
    #[Swag.NoInline]
    mtd const opIndex(value: Thing, extra: Thing)->u64 => .bias + value.value + extra.value
}

#[Swag.NoInline]
func laterThing(destination: *Thing)->Thing
{
    destination.value = 0
    return {value: 1}
}

// An implicit operator call has the same argument-evaluation boundary as a named call.
#test
{
    var value:  Thing         = Thing{value: 173}
    let reader: IndexedReader = IndexedReader{bias: 2}
    mustReject(func|ref value, reader|() { discard reader[value, laterThing(ref value)] })
    Swag.require(value.value == 173)
    let observed = reader[#copy value, laterThing(ref value)]
    Swag.require(observed == 176 and value.value == 0)
}

// The report starts with the write and the borrow: 'catchPanic' keeps 256 bytes of it.
func isBorrowReport(message: string)->bool
{
    const Prefix = "write of "
    const Middle = " bytes borrowed by "
    if message.count < Prefix.count or Swag.memcmp(message.buffer, Prefix.buffer, Prefix.count) != 0
    {
        return false
    }

    for i in message.count - Middle.count + 1
    {
        if Swag.memcmp(message.buffer + i, Middle.buffer, Middle.count) == 0
        {
            return true
        }
    }

    return false
}
