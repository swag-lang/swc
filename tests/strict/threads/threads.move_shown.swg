#global #[Swag.StrictSafety]
#global private
using Core

func alsoByReference() fail
{
    var name  = String.from("a")
    var total = 0_u64
    var group: Swag.TaskGroup
    group.spawn(func|#move name, ref total|() { total += name.length; })
    total = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func twoTasks() fail
{
    var name  = String.from("a")
    var other = String.from("a")
    var total = 0_u64
    var group: Swag.TaskGroup
    group.spawn(func|#move name, ref total|() { total += name.length; })
    group.spawn(func|#move other, ref total|() { total += other.length; })     // swc-expected-error {{strict_err_shared_write}}
    try group.join()
}

func outlived(group: *Swag.TaskGroup)
{
    var name  = String.from("a")
    var other = String.from("a")
    group.spawn(func|#move name, const other|() { discard name.length + other.length; })     // swc-expected-error {{strict_err_escaping_view}}
}

func movedView() fail
{
    var values: [4] u32
    var part = values[0 until 4]
    var group:  Swag.TaskGroup
    group.spawn(func|#move part|() { part[0] = 1; })
    values[1] = 1     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func waitsInATask(barrier: *Swag.Barrier) fail
{
    var name = String.from("a")
    var group: Swag.TaskGroup
    group.spawn(func|#move name, barrier|() { discard barrier.arrive(); discard name.length; })     // swc-expected-error {{strict_err_unbounded_wait}}
    try group.join()
}

// Right.
func apart()->u64 fail
{
    var name  = String.from("a")
    var other = String.from("a")
    var total: Swag.AtomicValue!{u64}
    var group: Swag.TaskGroup
    group.spawn(func|#move name, ref total|() { total.add(name.length); })
    group.spawn(func|#move other, ref total|() { total.add(other.length); })
    try group.join()
    return total.load()
}

// Right: called where it is.
func calledHere()->u64
{
    var name = String.from("a")
    let read = func|#move name|()->u64 => name.length
    return read() + read()
}
