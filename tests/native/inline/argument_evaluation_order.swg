#global private

// An inlined call evaluates each argument once, in order, before the body runs, as a call does.

struct Counter
{
    count: u32
    next:  maybe *Counter
}

impl Counter
{
    mtd bump()->u32
    {
        .count += 4
        return .count
    }
}

func afterBump(counter: *Counter, before: u32)->u32 => counter.bump() * 100 + before

#[Swag.Inline]
func afterBumpInline(counter: *Counter, before: u32)->u32
{
    return counter.bump() * 100 + before
}

#[Swag.Inline]
func afterStore(counter: *Counter, before: u32)->u32
{
    counter.count = 9
    return before
}

func pick(condition: bool, value: u32)->u32 => condition ? value : 0

func both(condition: bool, other: bool)->bool => condition and other

func swapped(first, second: u32)->u32 => second * 100 + first

#[Swag.Inline]
func detach(owner, node: *Counter)
{
    owner.next = null
    node.count += 1
}

// A body that changes the storage an argument was read from still sees the value of the call.
#test
{
    var counter = Counter{count: 1}
    Swag.require(afterBump(ref counter, counter.count) == 501)
    counter.count = 1
    Swag.require(afterBumpInline(ref counter, counter.count) == 501)
    counter.count = 1
    Swag.require(afterStore(ref counter, counter.count) == 1)
    Swag.require(counter.count == 9)
}

// An argument that runs a call runs it even when the body does not read the parameter.
#test
{
    var counter = Counter{count: 1}
    Swag.require(pick(false, counter.bump()) == 0)
    Swag.require(counter.count == 5)
    Swag.require(not both(false, counter.bump() != 0))
    Swag.require(counter.count == 9)
}

// Arguments run in the order of the call, whatever order the body reads the parameters in.
#test
{
    var counter = Counter{count: 0}
    Swag.require(swapped(counter.bump(), counter.bump()) == 804)
    counter.count = 0
    Swag.require(swapped(counter.bump(), counter.count) == 404)
}

// A pointer argument read from a field is taken before the body clears the field.
#test
{
    var node  = Counter{count: 1}
    var owner = Counter{next: ref node}
    detach(ref owner, unwrap owner.next)
    Swag.require(node.count == 2 and not owner.next)
}
