#global #[Swag.StrictSafety]
#global private
using Core

// A 'const' view reads only: what the value owns cannot be written, and tasks that share it cannot write what it leads to.

struct Node
{
    #[Swag.View]
    next:  maybe *Node
    value: u32
}

struct Leaf { value: u32 }

struct Counter { count: Swag.AtomicValue!{u32} }

struct Owner
{
    #[Swag.Owns]
    leaf: maybe *Leaf
    #[Swag.Owns]
    counter: maybe *Counter
}

impl Owner
{
    mtd opDrop()
    {
        .leaf    = null
        .counter = null
    }

    mtd const writes()
    {
        if let leaf = .leaf
        {
            leaf.value = 1     // swc-expected-error {{strict_err_unguarded_storage}}
        }
    }

    mtd const shows()->maybe *Leaf => .leaf

    // Right.
    mtd changes()
    {
        if let leaf = .leaf
        {
            leaf.value = 1
        }
    }

    // Right.
    mtd const reads()->u32 => .leaf == null ? 0_u32 : .leaf.value

    // Right.
    mtd const counts()
    {
        if let counter = .counter
        {
            counter.count.add(1)
        }
    }
}

func throughAResult(owner: *const Owner)
{
    if let leaf = owner.shows()
    {
        leaf.value = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

func setNext(node: *const Node)
{
    if let next = node.next
    {
        next.value = 1
    }
}

func readNext(node: *const Node)->u32
    where never writes
{
    return node.next == null ? node.value : node.next.value
}

func writtenInTurns(node: *const Node)
{
    parallel for |node| _ in 16_u64
    {
        setNext(node)     // swc-expected-error {{strict_err_shared_write}}
    }
}

func writtenInTwoTasks(node: *const Node, group: *Swag.TaskGroup)
    where lends node to group
{
    group.spawn(func|node|() { setNext(node); })
    group.spawn(func|node|() { setNext(node); })     // swc-expected-error {{strict_err_shared_write}}
}

func writtenBesideATask(node: *const Node, group: *Swag.TaskGroup)
    where lends node to group
{
    group.spawn(func|node|() { discard readNext(node); })
    setNext(node)     // swc-expected-error {{strict_err_lent_storage}}
}

// Right.
func readInTurns(node: *const Node, owner: *const Owner)
{
    parallel for |node, owner| _ in 16_u64
    {
        discard readNext(node)
        discard owner.reads()
        owner.counts()
    }
}

// Right.
func readInTwoTasks(node: *const Node, group: *Swag.TaskGroup)
    where lends node to group
{
    group.spawn(func|node|() { discard readNext(node); })
    group.spawn(func|node|() { discard readNext(node); })
}
