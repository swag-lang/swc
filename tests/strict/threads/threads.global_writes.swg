#global #[Swag.StrictSafety]
#global private
using Core

// Each way to write a global counts, wherever it is, and a global that nothing writes is right.

struct Table
{
    cells: [4] u32
    names: Array!{String}
}

var g_Field: Table     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Pointer: u32     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Element: [4] u32     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Captured: u32     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Returned: u32     // swc-expected-error {{strict_err_unguarded_storage}}

var g_Argument: Array!{u32}     // swc-expected-error {{strict_err_unguarded_storage}}

// Right: nothing writes them.
var g_Read: Table

var g_Unused: Array!{u32}

// Right: a type that every task can use.
struct Counters
{
    #[Swag.Level("Counters")]
    lock: Swag.Mutex
    #[Swag.GuardedBy("lock")]
    names: Array!{String}
    total: Swag.AtomicValue!{u32}
}

var g_Counters: Counters

func setIt(value: *u32)
{
    deref value = 1
}

func pointer()->*u32 => ref g_Returned

func writes(index: u64)
{
    g_Field.cells[1] = 2
    let value = ref g_Pointer
    setIt(value)
    g_Element[index] = 1
    let body = func|ref g_Captured|() { g_Captured = 1; }
    body()
    deref pointer() = 1
    g_Argument.clear()
}

func reads(index: u64)->u64
{
    Swag.scopedLock(ref g_Counters.lock)
    g_Counters.total.add(1)
    return g_Read.cells[index] + g_Read.names.count + g_Counters.names.count
}

func readsInATask() fail
{
    var total: Swag.AtomicValue!{u32}
    var group: Swag.TaskGroup
    group.spawn(func|ref total|() { total.add(g_Read.cells[0]); })
    try group.join()
}
