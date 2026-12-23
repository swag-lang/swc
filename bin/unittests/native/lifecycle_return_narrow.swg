#global private

// A struct narrow enough for a register returns as a wide one does when it has a hook. Returning a
// value its source keeps is a copy, and every use of a call result owns it: it is moved into a
// destination, or dropped once the expression ends.

struct Narrow
{
    count: maybe *s32
}

impl Narrow
{
    mtd opPostCopy()
    {
        if let count = .count
        {
            deref count += 1
        }
    }

    mtd opDrop()
    {
        if let count = .count
        {
            deref count -= 1
        }

        .count = null
    }

    #[Swag.NoInline]
    mtd const isLive()->bool => .count != null
}

// The hook of a field counts for the struct and the array that hold it.
struct NarrowWrapper
{
    inner: Narrow
}

// Only moves, on a value of four bytes.
struct NarrowMoved
{
    moves: s32
}

impl NarrowMoved
{
    mtd opPostMove() { .moves += 1 }
}

struct NarrowFloat
{
    value: f32
}

impl NarrowFloat
{
    mtd opPostCopy() { .value += 1 }
}

struct NarrowOwner
{
    held:    Narrow
    list:    [2] Narrow
    wrapper: NarrowWrapper
    float:   NarrowFloat
    locks:   s32
}

var GlobalNarrow: Narrow

impl NarrowOwner
{
    #[Swag.NoInline]
    mtd field()->Narrow
    {
        return .held
    }

    #[Swag.NoInline]
    mtd expression()->Narrow => .held

    #[Swag.NoInline]
    mtd element(index: u64)->Narrow
    {
        return .list[index]
    }

    #[Swag.NoInline]
    mtd wrapped()->NarrowWrapper
    {
        return .wrapper
    }

    #[Swag.NoInline]
    mtd floating()->NarrowFloat
    {
        return .float
    }

    #[Swag.NoInline]
    mtd guarded(full: bool)->Narrow
    {
        .locks += 1
        defer .locks -= 1
        if full
        {
            return .held
        }

        return {}
    }

    #[Swag.NoInline]
    mtd chosen(first: bool)->Narrow
    {
        return first ? .held : .list[1]
    }

    #[Swag.NoInline]
    mtd forwarded()->Narrow
    {
        return .field()
    }

    #[Swag.NoInline]
    mtd local()->Narrow
    {
        let copy = .held
        return copy
    }

    #[Swag.NoInline]
    mtd observed(seen: *bool)->Narrow
    {
        let copy = .held
        defer deref seen = copy.count != null
        return copy
    }

    #[Swag.NoInline]
    mtd fallible(valid: bool)->Narrow fail
    {
        if not valid
        {
            fail Swag.BaseError{"refused"}
        }

        return .held
    }

    #[Swag.Inline]
    mtd inlined()->Narrow
    {
        return .held
    }
}

#[Swag.NoInline]
func narrowPointee(source: *const Narrow)->Narrow
{
    return deref source
}

#[Swag.NoInline]
func narrowParameter(source: Narrow)->Narrow
{
    return source
}

#[Swag.NoInline]
func narrowGlobal()->Narrow
{
    return GlobalNarrow
}

#[Swag.NoInline]
func narrowLiteral(count: *s32)->Narrow
{
    deref count += 1
    return Narrow{count}
}

#[Swag.NoInline]
func narrowTake(value: Narrow)->bool => value.isLive()

#[Swag.NoInline]
func narrowMoved()->NarrowMoved
{
    var result: NarrowMoved
    return result
}

interface INarrow
{
    mtd share()->Narrow
}

impl INarrow for NarrowOwner
{
    mtd impl share()->Narrow
    {
        return .held
    }
}

// Each source leaves with one more reference, which its result gives back.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.held.count = ref count

    scope
    {
        let result = owner.field()
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.expression()
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.guarded(true)
        let empty  = owner.guarded(false)
        Swag.require(count == 2 and owner.locks == 0 and empty.count == null and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.chosen(true)
        let other  = owner.chosen(false)
        Swag.require(count == 2 and other.count == null and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.forwarded()
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.local()
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        var seen   = false
        let result = owner.observed(ref seen)
        Swag.require(seen and count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = owner.inlined()
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = narrowPointee(ref owner.held)
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = narrowParameter(owner.held)
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
    scope
    {
        let result = narrowLiteral(ref count)
        Swag.require(count == 2 and result.count == ref count)
    }

    Swag.require(count == 1)
}

// A field of a holder, a floating point value, a global, and a value that only moves.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.wrapper.inner.count = ref count
    scope
    {
        let result = owner.wrapped()
        Swag.require(count == 2 and result.inner.count == ref count)
        owner.list[1] = result.inner
        Swag.require(count == 3)
        let element = owner.element(1)
        Swag.require(count == 4 and element.count == ref count)
    }

    Swag.require(count == 2)
    owner.float.value = 2
    let float = owner.floating()
    Swag.require(float.value == 3)

    GlobalNarrow = owner.wrapper.inner
    Swag.require(count == 3)
    scope
    {
        let result = narrowGlobal()
        Swag.require(count == 4 and result.count == ref count)
    }

    GlobalNarrow = {}
    Swag.require(count == 2)
    let moved = narrowMoved()
    Swag.require(moved.moves == narrowMoved().moves)
}

// Every use of a call result gives back the reference the call returned.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.held.count = ref count

    discard owner.field()
    Swag.require(count == 1)
    discard narrowLiteral(ref count)
    Swag.require(count == 1)
    Swag.require(narrowTake(owner.field()))
    Swag.require(count == 1)
    Swag.require(narrowTake(narrowParameter(owner.field())))
    Swag.require(count == 1)
    Swag.require(owner.field().count == ref count)
    Swag.require(count == 1)
    Swag.require(owner.field().isLive())
    Swag.require(count == 1)
    for 3
    {
        discard owner.field()
        Swag.require(narrowTake(owner.field()))
    }

    Swag.require(count == 1)
    if owner.field().isLive() and narrowTake(owner.expression())
    {
        Swag.require(count == 1)
    }

    scope
    {
        var value: Narrow
        value = owner.field()
        Swag.require(count == 2)
        value = owner.field()
        Swag.require(count == 2)
        value = narrowParameter(value)
        Swag.require(count == 2)
        value = {}
        Swag.require(count == 1)
    }

    scope
    {
        var other: NarrowOwner
        other.held          = owner.field()
        other.list[0]       = owner.field()
        other.wrapper.inner = owner.field()
        Swag.require(count == 4)
        let wrapper = NarrowWrapper{owner.field()}
        Swag.require(count == 5 and wrapper.inner.isLive())
        let list: [2] Narrow = [owner.field(), narrowParameter(owner.held)]
        Swag.require(count == 7 and list[1].isLive())
        let both = (owner.field(), 1)
        Swag.require(count == 8 and both.item0.isLive())
    }

    Swag.require(count == 1)
    let flag = count == 1
    scope
    {
        let result = flag ? owner.field() : narrowGlobal()
        Swag.require(count == 2 and result.isLive())
    }

    Swag.require(count == 1)
}

#[Swag.NoInline]
func narrowBoth(owner: *NarrowOwner)->bool => owner.field().isLive() and narrowTake(owner.field())

// An operand that may not run drops its own temporaries: both the taken and the skipped path keep
// the count.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.held.count = ref count

    if owner.field().isLive() and narrowTake(owner.field())
    {
        Swag.require(count == 1)
    }

    if narrowTake(owner.element(0)) and narrowTake(owner.field())
    {
        Swag.require(false)
    }

    Swag.require(count == 1)
    if narrowTake(owner.field()) or narrowTake(owner.field())
    {
        Swag.require(count == 1)
    }

    let both = owner.field().isLive() and narrowTake(owner.field()) and count == 1
    Swag.require(both and count == 1)
    Swag.require(narrowBoth(ref owner) and count == 1)

    var turns = 0
    while turns < 3 and narrowTake(owner.field())
    {
        Swag.require(count == 1)
        turns += 1
    }

    for var i = 0; i < 3 and narrowTake(owner.field()); i += 1
    {
        Swag.require(count == 1)
    }

    Swag.require(count == 1)
    for pass in 2
    {
        let rank = pass == 0 ? cast(s32, narrowTake(owner.field())) : cast(s32, owner.field().isLive()) + 1
        Swag.require(rank == cast(s32, pass) + 1 and count == 1)
    }

    let chosen = narrowTake(owner.field()) ? 1 : 2
    Swag.require(chosen == 1 and count == 1)

    // The left side of 'orelse' always runs: its temporary ends with the expression that reads it.
    Swag.require(deref (owner.field().count orelse ref turns) == 2)
    Swag.require(count == 1)
    Swag.require((owner.element(0).count orelse ref turns) == ref turns)
}

struct NarrowName
{
    letters: [4] u8
}

impl NarrowName
{
    mtd opDrop() { .letters = [0, 0, 0, 0] }

    #[Swag.NoInline]
    mtd const view()->maybe [..] const u8 => .letters
}

#[Swag.NoInline]
func narrowName()->NarrowName => {letters: [1, 2, 3, 4]}

// The temporary behind the selected view lives until the statement has read it, then drops.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.held.count = ref count
    let last = (unwrap narrowName().view())[3]
    Swag.require(last == 4)
    let source = owner.field().count orelse ref count
    Swag.require(source == ref count and count == 1)
}

// Failures, function values, closures and interfaces keep the same contract.
#test
{
    var count = 1_s32
    var owner: NarrowOwner
    owner.held.count = ref count
    scope
    {
        let result = expect owner.fallible(true)
        Swag.require(count == 2 and result.isLive())
        discard expect owner.fallible(true)
        Swag.require(count == 2)
        let refused = catch owner.fallible(false) orelse Narrow{}
        Swag.require(count == 2 and not refused.isLive())
        Swag.require(narrowTake(expect owner.fallible(true)))
        Swag.require(count == 2)
    }

    Swag.require(count == 1)
    let pointer: func(*const Narrow)->Narrow = ref narrowPointee
    scope
    {
        let result = pointer(ref owner.held)
        Swag.require(count == 2 and result.isLive())
        discard pointer(ref owner.held)
        Swag.require(count == 2)
    }

    let source = ref owner
    let closure: func||()->Narrow = func|source|()->Narrow { return source.held }
    scope
    {
        let result = closure()
        Swag.require(count == 2 and result.isLive())
        Swag.require(narrowTake(closure()))
        Swag.require(count == 2)
    }

    let shared: INarrow = ref owner
    scope
    {
        let result = shared.share()
        Swag.require(count == 2 and result.isLive())
        discard shared.share()
        Swag.require(count == 2)
    }

    Swag.require(count == 1)
}
