#global private

/**
# Signature Clauses
After `where`, a function can also say what a call does that its types do not show: what its
result refers to, what it keeps, what it ends, which locks it takes. A clause is read by the
compiler, which refuses a name that does not exist, and it is part of the interface of the module.

> WARNING:
> The compiler compares the clauses with the body in a file with 'Swag.StrictSafety' only. In another
> file, a clause can say less than what the body does, and nothing reports it.

A clause never takes part in overload resolution, unlike a condition. A function can have both,
each with its own introducer.

A comma joins clauses with the same wording. `where ends a, b` has the same meaning as
`where ends a where ends b`. The list can name the places of `ends`, `holds`, `lends`, `result keeps`,
and `keeps` with the same subject, or the types of `ends any` and `drops`. The word `any` applies to
every item in its list. In `where lends a, b to group`, the target `group` applies to both places.

`result from a or b` still uses `or` for alternative sources. `ends tls`, `on`, `locks`, `waits`, and
`never` have their own clauses.
*/

/**
# Views
A place is a parameter, `me`, a global, or a field of one. `.items` is a field of the receiver.

| Clause | Meaning |
| --- | --- |
| `result from a or b` | The result refers to what `a` or `b` refers to |
| `result from nothing` | The result refers to nothing that the caller gave |
| `result keeps value` | The result is a new object, which refers to `value` |
| `result keeps value.next` | The same, for the object that the field `next` shows, or for what it owns |
| `.first keeps value` | After the call, `.first` refers to the object `value`, or to something that it owns |
| `.first keeps value.next` | The same, for the object that the field `next` shows |
| `ends .items` | The call can release `.items`, or move it |
| `ends any Pool`, `ends any Pool.items` | The same, for any object of this type |
| `ends released` | The same, for each clause of the group `released` |
| `ends tls` | The call can run other code of this thread, which changes its `tls` variables |
| `.items apart from other` | What the call ends of `.items` is not shown by `other`, nor by what it leads to |
| `drops T` | The call can end a value of type `T` |

A call cannot give a text, a slice or a value moved with `#move` that is in what `ends any` names: the function takes these as apart.

A clause `keeps` names what is kept, and not what this leads to. When the object has nothing of the type that is kept, by itself or
in what it owns, the clause means what the object shows: a pair of views has no text of its own, so `line keeps pair` is about the texts that
the pair shows. In a generic function, `keeps value` with a `value` of type `*T` means both, since the signature cannot name the fields of `T`.

`result keeps` names one object per item in its list. Use a field name for what the object owns or shows. A function
that returns a new object or one that `value` has says both `result from value` and `result keeps value`.

`apart from` goes with a clause `ends` for the same place or for the one that has it, and names one parameter or several, as in
`.items apart from first, second`. In a file with 'Swag.StrictSafety', the function keeps its views of these parameters after the end, and each
call proves that they are apart. Without the clause, the function loses its views of any other parameter of a type that can lead there.
*/

struct Pool
{
    items: maybe [..] const s32
    first: maybe *const s32
}

struct Step
{
    next: maybe *const Step
    rank: s32
}

struct Path
{
    current: maybe *const Step
}

impl Path
{
    mtd start(step: *const Step)
        where .current keeps step
    {
        .current = step
    }

    mtd startAfter(step: *const Step)
        where .current keeps step.next
    {
        .current = step.next
    }
}

impl Pool
{
    mtd keep(value: *const s32)
        where .first keeps value
    {
        .first = value
    }

    mtd clear()
        where ends .items
        where ends any Pool.first
    {
        .items = null
        .first = null
    }

    // Replaces the items, and returns the value that the caller still has.
    mtd replace(items: [..] const s32, kept: *const s32)->s32
        where .items keeps items
        where ends .items
        where .items apart from kept
    {
        .items = items
        return deref kept
    }
}

// All that a round of the program releases.
#[Swag.EndsGroup]
func released()
    where ends any Pool.first, Counter
{}

struct Counter
{
    value: s32
}

func runRound(pool: *Pool, counter: *Counter)
    where ends released
{
    pool.first    = null
    counter.value = 0
}

struct Walker
{
    step:  maybe *const Step
    total: s32
}

// The walker is new, and shows the step.
func makeWalker(step: *const Step)->*Walker
    where result keeps step
{
    let allocator = unwrap Swag.getContext().allocator
    var request   = Swag.AllocatorRequest{size: #sizeof(Walker)}
    allocator.alloc(ref request)
    let walker = cast(*Walker, unwrap request.address)
    deref walker = {step: step}
    return walker
}

func longest(a, b: string)->string
    where result from a or b
{
    return a.count > b.count ? a : b
}

var Answer = 42_s32

#test
{
    var pool: Pool
    pool.keep(ref Answer)
    Swag.require(pool.first != null)
    pool.clear()
    Swag.require(pool.first == null)

    pool.keep(ref Answer)
    var counter = Counter{1}
    runRound(ref pool, ref counter)
    Swag.require(pool.first == null and counter.value == 0)

    Swag.require(longest("one", "three") == "three")

    let numbers = [1, 2, 3]
    Swag.require(pool.replace(numbers, ref Answer) == 42)
    Swag.require(pool.items != null and pool.items.count == 3)

    let last  = Step{rank: 2}
    let first = Step{next: ref last, rank: 1}
    var path: Path
    path.start(ref first)
    path.startAfter(ref first)
    Swag.require(path.current != null and path.current.rank == 2)

    let walker = makeWalker(ref last)
    Swag.require(walker.step != null and walker.step.rank == 2)
    var request = Swag.AllocatorRequest{address: walker, size: #sizeof(Walker)}
    (unwrap Swag.getContext().allocator).free(ref request)
}

/**
# Locks and Threads

| Clause | Meaning |
| --- | --- |
| `holds .lock` | The caller has this lock |
| `locks Cache` | `Cache` is the lowest lock level that the call can take |
| `waits Cache` | The call can wait for something of this level that is not a lock |
| `waits` | The call can wait for something without a level: a task, a promise, a group |
| `on Main` | The function runs on this executor |
| `lends value to group` | The call leaves `value` to a task of `group` |
| `lends value` | The call lends `value` to its own tasks, until its end |
| `lends work`, for a closure | Several tasks can run `work` before the call returns |
| `lends work to group`, for a closure | One task of `group` runs `work` |

In a file with 'Swag.StrictSafety', a public function without `locks` nor `never locks` can take any
lock, so that nobody calls it with a lock held. Who calls a function with 'waits' has no lock either, and
says 'waits' too.

A closure given to a function with `lends work` is checked in such a file as the body of a 'parallel for': it reads
what it captured, and writes only atomic values and its own variables.

# Groups
A list of clauses `ends any` that many functions share can have one name: a function with 'Swag.EndsGroup', no
parameter, no result and an empty body. `ends` followed by this name says each clause of the group, for the
function and for its callers. A group only has clauses `ends any`, and `ends` with another group. No code can call
it nor take its address. A parameter with the same name goes first in a clause.

# Effects
`never` promises that a call does not do something: `panics`, `allocates`, `locks`, `waits`,
`recurses`, `varies` (give another result for the same arguments), `writes` (change something that the
caller can see), or `touches` followed by `disk`, `network` or `process`.
*/

func half(value: s32)->s32
    where never allocates
    where never writes
    where never touches disk
{
    return value / 2
}

#test
{
    Swag.require(half(8) == 4)
}

/**
# Conditions on the Arguments
A condition after `when` can use the parameters of the function. Each call tests it once the arguments
are computed, and stops the program when it does not hold. No configuration removes this test.

In a file with 'Swag.StrictSafety', the compiler has to prove the condition in place of testing it: from the
tests, the loops and the conditions that come before the call. A call that nothing proves is an error, so
that the condition costs nothing when the program runs. What a test says of a value in memory is
forgotten at each write that can reach it, and at each call that does not say `never writes`.

Such a function has no address and cannot implement a method of an interface, since a call through one of these
does not show the condition. The end and the copies of a value cannot have a condition either.
*/

func ratio(value, by: u32)->u32
    when by != 0
{
    return value / by
}

#test
{
    Swag.require(ratio(9, 3) == 3)
    let caught = Swag.catchPanic(func() { discard ratio(9, 0) })
    Swag.require(caught.raised)
}

/**
# The Words Stay Free
The words of a clause mean something at this place only. They are ordinary names anywhere else, in
a condition too.
*/

func sum!{ends: s32}(result, keeps: s32)->s32
    when ends > 0
{
    return result + keeps + ends
}

#test
{
    Swag.require(sum!{1}(2, 3) == 6)
}
