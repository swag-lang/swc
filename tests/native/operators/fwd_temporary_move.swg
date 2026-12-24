#global private

// A temporary passed to a '#fwd' parameter is handed over: an aggregate literal, typed or not,
// or a call result selects the move variant, which takes the value without running 'opPostCopy', and
// nothing is dropped twice. A named value still selects the copy variant, and '#move' still
// selects the move variant.

var g_copies: s32
var g_moves:  s32
var g_drops:  s32

struct Inner
{
    id: s32
}

impl Inner
{
    mtd opPostCopy()
    {
        g_copies += 1
    }

    mtd opPostMove()
    {
        g_moves += 1
    }

    mtd opDrop()
    {
        if .id
        {
            g_drops += 1
        }
    }
}

struct Holder
{
    inner: Inner
    tag:   s32
    pad:   [4] u64
}

struct Store
{
    items: [4] Holder
    count: u32
}

impl Store
{
    mtd add(value: #fwd Holder)
    {
        .items[.count] = #nodrop #fwd value
        .count         += 1
    }

    mtd drop()
    {
        for index in .count
        {
            Swag.drop(ref .items[index])
        }

        .count = 0
    }
}

#[Swag.NoInline]
func makeHolder(id: s32)->Holder => {inner: {id}, tag: 5}

#[Swag.NoInline]
func takeHolder(store: *Store, value: #fwd Holder)
{
    store.add(#fwd value)
}

func reset()
{
    g_copies = 0
    g_moves  = 0
    g_drops  = 0
}

#test
{
    reset()
    var store: Store
    var inner = Inner{1}
    store.add({inner: #move inner, tag: 2})
    Swag.require(g_copies == 0)
    Swag.require(g_drops == 0)
    Swag.require(store.items[0].inner.id == 1)
    Swag.require(store.items[0].tag == 2)
    store.drop()
    Swag.require(g_drops == 1)
}

// A typed literal with a runtime field reaches the call through its typing cast; it is still
// a temporary and is handed over.
#test
{
    reset()
    var store: Store
    var inner = Inner{6}
    store.add(Holder{inner: #move inner, tag: 2})
    Swag.require(g_copies == 0)
    Swag.require(g_drops == 0)
    Swag.require(store.items[0].inner.id == 6)
    store.drop()
    Swag.require(g_drops == 1)
}

#test
{
    reset()
    var store: Store
    store.add(makeHolder(9))
    Swag.require(g_copies == 0)
    Swag.require(g_drops == 0)
    Swag.require(store.items[0].inner.id == 9)
    store.drop()
    Swag.require(g_drops == 1)
}

#test
{
    reset()
    var store: Store
    takeHolder(ref store, (makeHolder(12)))
    Swag.require(g_copies == 0)
    Swag.require(g_drops == 0)
    Swag.require(store.items[0].inner.id == 12)
    store.drop()
    Swag.require(g_drops == 1)
}

var g_castSourceDrops: s32

struct CastSource
{
    id:  s32
    pad: [4] u64
}

impl CastSource
{
    #[Swag.NoInline]
    mtd const opCast()->Holder => makeHolder(.id)

    #[Swag.NoInline]
    mtd const opCast()->string => .id == 36 ? "owned" : ""

    mtd opDrop()
    {
        if .id
        {
            g_castSourceDrops += 1
        }
    }
}

impl Holder
{
    #[Swag.Implicit]
    mtd opSet(text: string) { .inner.id = cast(s32, text.count) }
}

#[Swag.NoInline]
func makeCastSource(id: s32)->CastSource => {id}

// A value-producing conversion leaves its input with its own lifetime.
#test
{
    reset()
    g_castSourceDrops = 0
    var store: Store
    takeHolder(ref store, (cast(Holder, makeCastSource(33))))
    Swag.require(g_castSourceDrops == 1)
    Swag.require(store.items[0].inner.id == 33)

    takeHolder(ref store, cast(Holder, (makeCastSource(34))))
    Swag.require(g_castSourceDrops == 2)
    Swag.require(store.items[1].inner.id == 34)

    takeHolder(ref store, cast(Holder, makeCastSource(35)))
    Swag.require(g_castSourceDrops == 3)
    Swag.require(store.items[2].inner.id == 35)

    takeHolder(ref store, cast(Holder, cast(string, makeCastSource(36))))
    Swag.require(g_castSourceDrops == 4)
    Swag.require(store.items[3].inner.id == 5)
    Swag.require(g_copies == 0 and g_drops == 0)
    store.drop()
    Swag.require(g_drops == 4)
}

#test
{
    reset()
    var store: Store
    scope
    {
        var named = Holder{inner: {3}, tag: 4}
        store.add(named)
        Swag.require(g_copies == 1)
        store.add(#move named)
        Swag.require(g_copies == 1)
        Swag.require(named.inner.id == 0)
    }
    Swag.require(g_drops == 0)
    Swag.require(store.items[0].inner.id == 3 and store.items[1].inner.id == 3)
    store.drop()
    Swag.require(g_drops == 2)
}

// In the move variant, '#fwd value' inside an aggregate literal moves the parameter into the
// field, exactly as '#move value' would.
struct Entry!{T}
{
    tag:   s32
    value: T
}

struct Slot!{T}
{
    last: Entry!{T}
}

impl Slot
{
    mtd put(value: #fwd T)
    {
        var entry = Entry!{T}{tag: 1, value: #fwd value}
        .last = #move entry
    }
}

#test
{
    reset()
    scope
    {
        var slot: Slot!{Inner}
        var named = Inner{7}
        slot.put(#move named)
        Swag.require(named.id == 0)
        Swag.require(slot.last.value.id == 7)
        slot.put(Inner{8})
        Swag.require(slot.last.value.id == 8)
        Swag.require(g_drops == 1)
        var other = Inner{9}
        slot.put(other)
        Swag.require(g_copies == 1)
        Swag.require(g_drops == 2)
        Swag.require(other.id == 9 and slot.last.value.id == 9)
    }
    Swag.require(g_drops == 4)
}
