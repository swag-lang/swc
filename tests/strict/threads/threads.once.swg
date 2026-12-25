#global #[Swag.StrictSafety]
#global #[Swag.LevelOrder("Low", "High")]
#global private
using Core

// A `Swag.Once` makes its value under a lock of its own, and every task then reads this value without a lock.

struct Table
{
    values: [16] u32
}

struct Service
{
    #[Swag.Level("Low")]
    lock: Swag.Mutex

    #[Swag.GuardedBy("lock")]
    count: u32

    #[Swag.Level("High")]
    limits: Swag.Once!{Table}
}

struct Node
{
    #[Swag.View]
    next:  maybe *Node
    value: u32
}

var g_Node:  Swag.Once!{Node}
var g_Table: Swag.Once!{Table}

#[Swag.Level("High")]
var g_HighTable: Swag.Once!{Table}

#[Swag.Level("Low")]
var g_LowLock: Swag.Mutex

#[Swag.Level("High")]
var g_HighLock: Swag.Mutex

#[Swag.GuardedBy("g_LowLock")]
var g_Size: u32

#[Swag.GuardedBy("g_HighLock")]
var g_Length: u32

#[Swag.Level("Low")]
var g_LowTable: Swag.Once!{Table}

func numbers(value: u32)->Table
{
    var result: #returntype
    for i in 16_u64
    {
        result.values[i] = value
    }

    return result
}

func use(values: *const Table) { discard values.values[0]; }

func lendsWhatIsBehindTheValue()
{
    let node = g_Node.get(func()->Node => {null})
    parallel for |node| index in 16_u32
    {
        if let next = node.next { next.value = cast(u32, index); }     // swc-expected-error {{strict_err_shared_write}}
    }
}

func passesWhatIsBehindTheValue(group: *Swag.TaskGroup)
{
    let node = g_Node.get(func()->Node => {null})
    let next = unwrap node.next
    group.spawn(func|next|() { next.value = 1; })     // swc-expected-error {{strict_err_not_sendable}}
}

func takesALockBelow()
{
    let values = g_HighTable.get(func()->Table {     // swc-expected-error {{strict_err_lock_order}}
        Swag.scopedLock(ref g_LowLock)
        return numbers(g_Size)
    })
    use(values)
}

func isUnderALockOfTheSameLevel()
{
    Swag.scopedLock(ref g_HighLock)
    use(g_HighTable.get(func()->Table => numbers(1)))     // swc-expected-error {{strict_err_lock_order}}
}

func asksForItself()
{
    use(g_HighTable.get(func()->Table => (deref g_HighTable.get(func()->Table => numbers(1)))))     // swc-expected-error {{strict_err_lock_order}}
}

func hidesWhatItTakes(make: func||()->Table)
{
    use(g_HighTable.get(make))     // swc-expected-error {{strict_err_lock_order}}
}

public func hidesItsLock()     // The signature does not tell which lock it takes.
    where never locks
{
    use(g_HighTable.get(func()->Table => numbers(1)))     // swc-expected-error {{strict_err_effect}}
}

func outlivesIt(group: *Swag.TaskGroup)
{
    var once: Swag.Once!{Table}
    let values = once.get(func()->Table => numbers(1))
    group.spawn(func|values|() { use(values); })     // swc-expected-error {{strict_err_escaping_view}}
}

// Right.
func reads()->u32 => g_Table.get(func()->Table => numbers(1)).values[3]

// Right: nothing changes the value after, so a task reads it without a lock.
func readsInTasks()
{
    let values = g_Table.get(func()->Table => numbers(1))
    parallel for |values| index in 16_u64
    {
        discard values.values[index]
    }

    parallel for index in 16_u64
    {
        discard g_Table.get(func()->Table => numbers(1)).values[index]
    }
}

// Right: the lock that the closure takes is above.
func takesALockAbove()
{
    use(g_LowTable.get(func()->Table {
        Swag.scopedLock(ref g_HighLock)
        return numbers(g_Length)
    }))
}

// Right: the levels go up.
func isUnderALockBelow(service: *Service)
{
    Swag.scopedLock(ref service.lock)
    let limits = service.limits.get(func()->Table => numbers(4))
    service.count += limits.values[0]
}

// Right: the signature tells it.
public func tellsItsLock()
    where locks High
{
    use(g_HighTable.get(func()->Table => numbers(1)))
}
