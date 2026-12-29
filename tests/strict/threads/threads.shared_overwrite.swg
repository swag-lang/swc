#global #[Swag.StrictSafety]
#global private
using Core

// A lock and an atomic are made once and then used by their operations, which every task can do at the same time. An assignment over one
// writes around them, so it needs trust, wherever the storage is.

struct Counter
{
    count: Swag.AtomicValue!{u32}
}

struct Outer
{
    name:  u32
    inner: [2] Counter
}

struct Door
{
    #[Swag.Level("Door")]
    lock: Swag.Mutex
}

func reset(counter: *Counter)
{
    deref counter = {}     // swc-expected-error {{strict_err_untrusted_operation}}
}

func resetThrough(counter: *Counter)
{
    reset(counter)
}

func bump(counter: *Counter)
{
    discard counter.count.add(1)
}

func byCall() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { resetThrough(ref one) })
    bump(ref one)
    try group.join()
}

func whole() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { one = {} })     // swc-expected-error {{strict_err_untrusted_operation}}
    bump(ref one)
    try group.join()
}

func oneField() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { one.count = {} })     // swc-expected-error {{strict_err_untrusted_operation}}
    group.spawn(func|ref one|() { bump(ref one) })
    try group.join()
}

func turns()
{
    var one: Counter
    parallel for |ref one| i in 8
    {
        if i == 0
        {
            one = {}     // swc-expected-error {{strict_err_untrusted_operation}}
        }
        else
        {
            bump(ref one)
        }
    }
}

// The one who made it has a task that uses it.
func byTheOwner() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|() { bump(ref one) })
    one = {}     // swc-expected-error {{strict_err_untrusted_operation}}
    try group.join()
}

func nested(outer: *Outer)
{
    outer.inner[1] = {}     // swc-expected-error {{strict_err_untrusted_operation}}
}

func movedOver(counter: *Counter)
{
    var other: Counter
    deref counter = #move other     // swc-expected-error {{strict_err_untrusted_operation}}
}

func startedAgain(counter: *Counter)
{
    Swag.init(counter)     // swc-expected-error {{strict_err_untrusted_operation}}
}

func overLock(door: *Door)
{
    door.lock = {}     // swc-expected-error {{strict_err_untrusted_operation}}
}

// Right: a value is made, and then its operations are used.
func made()->Counter
{
    var many: [4] Counter
    var list: Array!{Counter}
    list.resize(2)
    let outer = Outer{name: 1}
    discard many[0].count.add(outer.name)
    discard list[0].count.add(1)
    return {}
}

// Right: what has no lock and no atomic of its own is assigned as before.
func names(outer: *Outer, values: *Array!{u32})
{
    outer.name = 2
    values[0] = 3
}

// Right: somebody read it.
#[Swag.Trusted("Nothing else has the counter yet")]
func prepare(counter: *Counter)
{
    deref counter = {}
}

struct Gate
{
    count: Swag.AtomicValue!{u32}
    ready: Swag.Condition
}

struct Plain
{
    count: u32
}

func enter(gate: *Gate)
{
    discard gate.count.add(1)
}

// Right: two tasks use the operations of the elements of one slice.
func gates(list: [..] Gate) fail
    where lends list
{
    var group: Swag.TaskGroup
    group.spawn(func|list|() { enter(ref list[0]) })
    group.spawn(func|list|() { enter(ref list[0]) })
    try group.join()
}

// What has no atomic of its own is not for two tasks.
func plains(list: [..] Plain) fail
    where lends list
{
    var group: Swag.TaskGroup
    group.spawn(func|list|() { list[0].count = 1 })
    group.spawn(func|list|() { list[0].count = 2 })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func overElement(list: [..] Gate) fail
    where lends list
{
    var group: Swag.TaskGroup
    group.spawn(func|list|() { list[0] = {} })     // swc-expected-error {{strict_err_untrusted_operation}}
    group.spawn(func|list|() { enter(ref list[0]) })
    try group.join()
}

func moveThrough(counter: *Counter)
{
    var other = #move deref counter     // swc-expected-error {{strict_err_untrusted_operation}}
    bump(ref other)
}

func moveCaptured() fail
{
    var one: Counter
    var group: Swag.TaskGroup
    group.spawn(func|ref one|()
    {
        var other = #move one     // swc-expected-error {{strict_err_untrusted_operation}}
        bump(ref other)
    })
    bump(ref one)
    try group.join()
}

// Right: the variable is the function's own.
func moveOwn()
{
    var one: Counter
    var other = #move one
    bump(ref other)
}
