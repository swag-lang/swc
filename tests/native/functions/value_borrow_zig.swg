#global private

// Reduced from ziglang/zig#5973: a mutable parent aliases its by-value field.
// The wider field exercises Swag's indirect ABI; the small field uses a register.
struct Thing { value, padding1, padding2: u64 }
struct State { thing: Thing }

#[Swag.NoInline]
func inner(state: *State, thing: Thing)->u64
{
    let before = thing.value
    state.thing.value = 0
    return before + thing.value
}

struct SmallThing { value: u32 }
struct SmallState { thing: SmallThing }

#[Swag.NoInline]
func innerSmall(state: *SmallState, thing: SmallThing)->u32
{
    let before = thing.value
    state.thing.value = 0
    return before + thing.value
}

#test
{
    var state: State = State{thing: Thing{value: 10}}
    let observed     = inner(ref state, #copy state.thing)
    Swag.require(observed == 20)
    Swag.require(state.thing.value == 0)

    var small: SmallState = SmallState{thing: SmallThing{value: 10}}
    let smallObserved     = innerSmall(ref small, small.thing)
    Swag.require(smallObserved == 20)
    Swag.require(small.thing.value == 0)
}

var globalThing: Thing

#[Swag.NoInline]
func changeGlobal(thing: Thing)->u64
{
    globalThing.value = 1
    return thing.value
}

#test
{
    globalThing.value = 10
    let observed = changeGlobal(#copy globalThing)
    Swag.require(observed == 10)
    Swag.require(globalThing.value == 1)
}

var copyCount, dropCount, evaluationCount: u32

struct Counted { value, padding1, padding2: u64 }
impl Counted
{
    mtd opPostCopy() { copyCount += 1
        .value += 1 }
    mtd opDrop() { dropCount += 1 }
}

#[Swag.NoInline]
func observe(value: Counted, original: *const Counted)->u64
{
    Swag.assert(ref value != original)
    return value.value
}

#[Swag.NoInline]
func source(value: *Counted)->*Counted
{
    evaluationCount += 1
    return value
}

#test
{
    copyCount, dropCount, evaluationCount = 0
    var value: Counted = Counted{value: 10}
    let observed       = observe(#copy deref source(ref value), ref value)
    Swag.require(observed == 11 and value.value == 10)
    Swag.require(copyCount == 1 and evaluationCount == 1)
    Swag.require(dropCount == 1)
}

// A copied element survives a growth that may release the previous allocation.
#[Swag.NoInline]
func appendWithGrowth(data: *[*] Thing, item: Thing)
{
    deref data      = expect cast([*] Thing, testRealloc(deref data, 2 * #sizeof(Thing)))
    (deref data)[1] = item
}

#test
{
    var data = expect cast([*] Thing, testAlloc(#sizeof(Thing)))
    defer testFree(data)
    data[0] = {value: 17}
    appendWithGrowth(ref data, #copy data[0])
    Swag.require(data[0].value == 17 and data[1].value == 17)
}

#[Swag.NoInline]
func replaceText(text: string, original: *string)->u64
{
    deref original = "changed"
    return text.count
}

#test
{
    var text     = "abc"
    let observed = replaceText(#copy text, ref text)
    Swag.require(observed == 3 and text == "changed")
}

#test
{
    copyCount, dropCount = 0
    var value: Counted = Counted{value: 20}
    scope
    {
        var snapshot = #copy value
        Swag.require(snapshot.value == 21 and value.value == 20)
        Swag.require(copyCount == 1 and dropCount == 0)
        snapshot.value = 23
        Swag.require(value.value == 20)
    }
    Swag.require(dropCount == 1)
}

#[Swag.NoInline]
func observeArray(values: [2] Counted, original: *const ([2] Counted))->u64
{
    Swag.assert(ref values != original)
    return values[0].value + values[1].value
}

#test
{
    copyCount, dropCount = 0
    var values: [2] Counted = [Counted{value: 3}, Counted{value: 5}]
    let observed = observeArray(#copy values, ref values)
    Swag.require(observed == 10)
    Swag.require(copyCount == 2 and dropCount == 2)
    Swag.require(values[0].value == 3 and values[1].value == 5)
}

#[Swag.NoInline]
func observeSelected(selectFirst: bool, first, second: *Counted)->u64
{
    return observe(selectFirst ? #copy deref first : #copy deref second, selectFirst ? first : second)
}

#test
{
    copyCount, dropCount = 0
    var first:  Counted = Counted{value: 3}
    var second: Counted = Counted{value: 5}
    let observed        = observeSelected(false, ref first, ref second)
    Swag.require(observed == 6)
    Swag.require(copyCount == 1)
    Swag.require(dropCount == 1)
    let firstObserved = observeSelected(true, ref first, ref second)
    Swag.require(firstObserved == 4 and copyCount == 2 and dropCount == 2)
}

#[Swag.NoInline]
func returnCopy(value: *const Counted)->Counted => #copy deref value

#[Swag.Inline]
func observeInlineCopy(value: *const Counted)->u64
{
    return observe(#copy deref value, value)
}

#test
{
    copyCount, dropCount = 0
    var value: Counted = Counted{value: 12}
    scope
    {
        let snapshot = returnCopy(ref value)
        Swag.require(snapshot.value == 13 and copyCount == 1 and dropCount == 0)
    }
    Swag.require(dropCount == 1)
    let observed = observeInlineCopy(ref value)
    Swag.require(observed == 13 and copyCount == 2 and dropCount == 2)
}

func makeCopiedThing()->Thing => #copy Thing{value: 31}

var initializedCopy: Thing = #run makeCopiedThing()

#test
{
    Swag.require(initializedCopy.value == 31)
}

#[Swag.NoInline]
func observeBeforeDeferredCleanup(value: *const Counted)->u64
{
    defer Swag.assert(dropCount == 1)
    return observe(#copy deref value, value)
}

#test
{
    copyCount, dropCount = 0
    var value: Counted = Counted{value: 9}
    let observed       = observeBeforeDeferredCleanup(ref value)
    Swag.require(observed == 10 and dropCount == 1)
}

#[Swag.NoInline]
func mutateBoxBesideValue(value: Thing, boxed: any)->u64
{
    let target = assume cast(*u64, boxed)
    deref target = 37
    return value.value
}

#test
{
    var value: Thing = Thing{value: 19}
    let observed     = mutateBoxBesideValue(value, #copy value.value)
    Swag.require(observed == 19 and value.value == 19)
}

struct NestedCounted
{
    field: Counted
    tag:   u64
}

impl NestedCounted
{
    mtd opPostCopy() { .tag += 1 }
}

#[Swag.NoInline]
func observeNested(value: NestedCounted)->u64
{
    globalThing.value = 0
    return value.field.value + value.tag
}

#test
{
    copyCount, dropCount = 0
    var value: NestedCounted = NestedCounted{field: Counted{value: 10}, tag: 20}
    Swag.require(observeNested(#copy value) == 32)
    Swag.require(value.field.value == 10 and value.tag == 20)
    Swag.require(copyCount == 1 and dropCount == 1)
}

func makeNestedSnapshot()->u64
{
    var value: NestedCounted = NestedCounted{field: Counted{value: 10}, tag: 20}
    return observeNested(#copy value)
}

const NESTED_SNAPSHOT = #run makeNestedSnapshot()
#assert(NESTED_SNAPSHOT == 32)
