#global #[Swag.StrictSafety]
#global private
using Core

// 'join' can run another task on this thread, which changes the variables 'tls'.

struct Scratch
{
    bytes: [16] u8
    count: u64
}

impl Scratch
{
    mtd const toSlice()->[..] const u8 => .bytes[0 until .count]
}

tls var g_Scratch: Scratch

#[Swag.Level("Low")]
var g_Lock: Swag.Mutex

func append(text: string)
{
    g_Scratch.count = text.count
    for i in text.count
    {
        g_Scratch.bytes[i] = text[i]
    }
}

func heldAcrossJoin() fail
{
    append("a")
    let text = g_Scratch.toSlice()
    var group: Swag.TaskGroup
    group.spawn(func() { append("b"); })
    try group.join()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func heldAcrossALoop()
{
    append("a")
    let text = g_Scratch.toSlice()
    parallel for 4 { append("b"); }
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func joinsSaid(group: *Swag.TaskGroup) fail
    where ends tls where waits Pool
{
    try group.join()
}

func heldAcrossACall(group: *Swag.TaskGroup) fail
{
    let text = g_Scratch.toSlice()
    try joinsSaid(group)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func shown()->[..] const u8 => g_Scratch.toSlice()

func throughAFunction() fail
{
    let text = shown()
    var group: Swag.TaskGroup
    group.spawn(func() { append("b"); })
    try group.join()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func acrossAnUnknownCall(call: func())->u64
{
    let text = g_Scratch.toSlice()
    call()
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}

// Its callers would not know that it belongs to the thread.
public func leaves()->[..] const u8
{
    return g_Scratch.toSlice()     // swc-expected-error {{strict_err_wrong_result}}
}

public func joinsQuietly() fail
    where locks Low
{
    var group: Swag.TaskGroup
    group.spawn(func() { g_Scratch.count = 0; })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()     // swc-expected-error {{strict_err_missing_clause}}
}

func quiet()
    where never locks
{
}

// Right: nothing runs meanwhile.
func acrossAQuietCall()->u64
{
    let text = g_Scratch.toSlice()
    quiet()
    g_Scratch.bytes[0] = 0
    return text.count
}

// Right: it is taken again.
func takenAgain() fail
{
    append("a")
    discard g_Scratch.toSlice().count
    var group: Swag.TaskGroup
    group.spawn(func() { append("b"); })
    try group.join()
    discard g_Scratch.toSlice().count
}

// Right: a copy belongs to this task.
func copied() fail
{
    append("a")
    let copy = g_Scratch
    var group: Swag.TaskGroup
    group.spawn(func() { append("b"); })
    try group.join()
    discard copy.toSlice().count
}
