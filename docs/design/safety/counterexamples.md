# Counterexamples

Programs that the first version of the [design](README.md) accepted, found by a review on paper on 2026-12-24. Each one must be
refused. They are the first cases of the Attacker, and the syntax is the one of the proposal: nothing here compiles yet.

## Lending that no signature shows: data race

```swag
func f(a, b: *Counter)
{
    var g: Swag.TaskGroup
    g.spawn(func|const a|() { read(a.n); })
    b.n += 1                             // 'a' and 'b' can be the same: 'f(ref c, ref c)'
    try g.join()
}

start(ref g, ref c)                      // Spawns a child that writes 'c'
c.n += 1

g.spawn(body)                            // 'body: func||()' captured a variable by 'ref'
g.spawn(body)

g.spawn(func|ref app.doc|() { })         // 'app' is a global, and 'tick' writes 'app.doc'
tick()
```

## Two paths to one object: use after release

```swag
let a = table.get(first)                 // The same window as 'b'
let b = table.get(second)
let v = ref b.items[0]
a.items.clear()
use(v)

let p = ref holder                       // 'holder' is a view
p.text = name.toString()
name.clear()
Swag.print(holder.text)

table.get(inner).child = #move root      // 'inner' is in 'root': nobody releases the circle
```

## The end of a value: use after release, then deadlock

```swag
let w = wndTable.get(h)
windows.clear()                          // Array!{Own!{Wnd}}
w.paint()

let held = scopedLock(cache.lock)
cache.jobs.removeAt(0)                   // Array!{Task}: waits for a body that needs 'cache.lock'
```

## An obligation that no task owes: deadlock

```swag
stash.set(#move sender)                  // A guarded global
receiver.receive()

func onClick()
    where on Ui
{
    ui.submit(func|#move sender|() { sender.send(1); })     // Behind this very function
    discard receiver.receive()
}

tx.send(1)                               // A channel with one place, whose two ends are in this task
tx.send(2)
```

## A wait that gives back its lock

```swag
let v = ref queue.items[0]
queue.lock.waitUntil(isReady, 100)       // Another task empties the queue
use(v)

first.waitUntil(isReady, 100)            // Under 'second', taken after 'first': takes 'first' again
lock.waitUntil(func||()->bool => stop.load(), 100)     // Nothing wakes when an atomic changes

let held = scopedLock(a.lock)
a = other
a.items.clear()                          // The lock of another object
```

## Partitions that meet: data race

```swag
values[index]         = 1                // In partition 4
values[index * 4 + k] = 2                // In partition 1
values[index] = values[index + 1]
counters[index].n += 1                   // Two elements that lead to one counter

parallel for |ref values| i in 4
{
    parallel for |ref values| j in 8 { values[j] = 1; }
}
```

## Links to the parent

- Nodes held by value in an `Array` that grows: the `Up` fields of their children show the old place, unless they follow.
- A node with an `Up` field in an `Array`: nobody writes this field.
- Two types that own each other, and a circle through both: climbing the `Up` fields of one type does not see it.
- An `opDrop` that reads a field of its parent, when the parent releases this field first.
- Two children lent to two tasks, which both write to their parent.
- An object moved to another task that a `Handle` still finds.

## What is not in the text of the function

```swag
let v = scratch.toString()               // 'scratch' is 'tls'
try group.join()                         // Runs a child here, which clears 'scratch'
Swag.print(v)

var out: Array!{u32}
withAllocator(arena) { fill(ref out); }  // 'out' takes the arena at its first growth
arena.release()
Swag.print(out[0])

if index < a.count { b.count = 0; a.at(index); }       // 'a' and 'b' are the same
```

## Loops that wait

- Two tasks that each hold a lock and try the other one until it is free.
- A task that helps the pool, and runs on its own stack a work that waits for it.

## Origins that come late

```swag
for _ in 4
{
    use(a)
    a = b
    b = c
    c = ref list[0]
    list.clear()                         // Ends 'a' too, two turns later
}
```
