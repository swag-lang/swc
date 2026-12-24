#global #[Swag.StrictSafety]
#global private
using Core

// Two more defects of this repository between threads, reduced to what was wrong.

struct Node
{
    state: Swag.AtomicValue!{u32}
    shard: u32
}

// The scheduler published that a node was queued before it wrote in which list, and a join searched the list that the node had left.
func publishedTooEarly(node: *Node)->u32 fail
{
    var found = Swag.AtomicValue!{u32}{}
    var group: Swag.TaskGroup
    group.spawn(func|node, ref found|()
    {
        if node.state.load() == 1
        {
            found.store(node.shard)
        }
    })

    node.state.store(1)
    node.shard = 3     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
    return found.load()
}

// A task read through a pointer what its caller still wrote.
func throughACapturedPointer(total: *u32, task: *Swag.Task!{void})
{
    task.submit(func|total|() { discard deref total + #wrap 1; })
    deref total = 2     // swc-expected-error {{strict_err_lent_storage}}
    task.wait()
}

// Right: the list was named before the task could see the node.
func namedFirst(node: *Node)->u32 fail
{
    var found = Swag.AtomicValue!{u32}{}
    node.shard = 3
    var group: Swag.TaskGroup
    group.spawn(func|node, ref found|()
    {
        if node.state.load() == 1
        {
            found.store(node.shard)
        }
    })

    node.state.store(1)
    try group.join()
    return found.load()
}

struct AtomicNode
{
    state: Swag.AtomicValue!{u32}
    shard: Swag.AtomicValue!{u32}
}

// Right for the checker: no storage is broken, and the reader can still see an old list.
func bothAtomic(node: *AtomicNode)->u32 fail
{
    var found = Swag.AtomicValue!{u32}{}
    var group: Swag.TaskGroup
    group.spawn(func|node, ref found|() { found.store(node.state.load() == 1 ? node.shard.load() : 0); })
    node.state.store(1)
    node.shard.store(3)
    try group.join()
    return found.load()
}
