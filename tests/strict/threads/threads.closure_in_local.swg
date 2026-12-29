#global #[Swag.StrictSafety]
#global public

// A closure parameter can go to a field of a local struct whose address goes to functions: the closure only runs during the call
// when no function lets the field, or an address of the struct, leave.

alias Sink = func||(value: s32)

struct Pump
{
    #[Swag.View]
    read: Sink
    #[Swag.View]
    write: Sink
    total: s32
}

struct Saved
{
    #[Swag.View]
    pump: maybe *Pump
}

tls var g_Sink:  maybe Sink
tls var g_Pump:  maybe *Pump
tls var g_Sinks: maybe *Sink

func calls(pump: *Pump)
{
    let write = pump.write
    write(pump.total)
    pump.read(1)
}

func passesOn(pump: *Pump, count: u32)
{
    calls(pump)
    if count != 0
    {
        passesOn(pump, count - 1)
    }
}

func keepsField(pump: *Pump)
{
    g_Sink = pump.write     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsAddress(pump: *Pump)
{
    g_Pump = pump     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsDeeper(pump: *Pump)
{
    keepsField(pump)
}

func keepsStruct(pump, out: *Pump)
{
    deref out = deref pump     // swc-expected-error {{strict_err_missing_clause}}
}

func returnsAddress(pump: *Pump)->*Pump
{
    return pump
}

func givesToTask(pump: *Pump) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|pump|() { pump.write(1) })     // swc-expected-error {{strict_err_missing_clause}}
    try group.join()
}

func holds(saved: *Saved, pump: *Pump)
{
    saved.pump = pump     // swc-expected-error {{strict_err_missing_clause}}
}

// Right: the callees only call the closures, however deep they are.
func run(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    calls(ref pump)
    passesOn(ref pump, 2)
}

// Right: the struct goes to another variable, and an address of it to a variable that only holds it.
func copied(read, write: Sink)
{
    var pump  = Pump{read: read, write: write}
    var other = pump
    let again = ref other
    calls(again)
}

func fieldKept(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    keepsField(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func addressKept(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    keepsAddress(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func keptDeeper(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    keepsDeeper(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func structKept(read, write: Sink, out: *Pump)
{
    var pump = Pump{read: read, write: write}
    keepsStruct(ref pump, out)     // swc-expected-error {{strict_err_missing_clause}}
}

func addressReturned(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    g_Pump = returnsAddress(ref pump)     // swc-expected-error {{strict_err_ended_view}} {{strict_err_escaping_view}} {{strict_err_missing_clause}}
}

func addressToTask(read, write: Sink) fail
{
    var pump = Pump{read: read, write: write}
    try givesToTask(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func addressHeld(read, write: Sink, saved: *Saved)
{
    var pump = Pump{read: read, write: write}
    holds(saved, ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func addressThroughValue(read, write: Sink, other: func(*Pump))
{
    var pump = Pump{read: read, write: write}
    other(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func copiedOut(read, write: Sink, out: *Pump)
{
    var pump = Pump{read: read, write: write}
    deref out = pump     // swc-expected-error {{strict_err_missing_clause}}
}

func fieldOut(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    g_Sink = pump.write     // swc-expected-error {{strict_err_missing_clause}}
}

// The address of the field after a plain function is where the capture of a closure would be: this function is not one.
struct Plain
{
    keep: func(*Pump)
    #[Swag.View]
    after: Pump
}

func besideAFunction(read, write: Sink, keep: func(*Pump))
{
    var plain = Plain{keep: keep, after: {read: read, write: write}}
    plain.keep(ref plain.after)     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsValue(action: Sink)
{
    g_Sink = action     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsSink(sink: *Sink)
{
    g_Sinks = sink     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsCopy(pump: *Pump)
{
    let write = pump.write
    g_Sink = write     // swc-expected-error {{strict_err_missing_clause}}
}

func givesValue(pump: *Pump)
{
    keepsValue(pump.write)
}

func givesFieldAddress(pump: *Pump)
{
    keepsSink(ref pump.write)
}

func valueKept(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    keepsCopy(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func argumentKept(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    givesValue(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func fieldAddressKept(read, write: Sink)
{
    var pump = Pump{read: read, write: write}
    givesFieldAddress(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func addressReassigned(read, write: Sink, other: *Pump)
{
    var pump    = Pump{read: read, write: write}
    var current = ref pump     // swc-expected-error {{strict_err_missing_clause}}
    calls(current)
    current = other
    calls(current)
}

func addressOfAddress(read, write: Sink, keep: func(**Pump))
{
    var pump    = Pump{read: read, write: write}
    var current = ref pump     // swc-expected-error {{strict_err_missing_clause}}
    keep(ref current)
}

// Right: a closure that captures a reference of a parameter goes to the struct too, and only calls it.
func wrapped(read, write: Sink)
{
    let input = func|source = ref read|(value: s32) { (deref source)(value) }
    var pump  = Pump{read: input, write: write}
    calls(ref pump)
}

func wrappedKept(read, write: Sink)
{
    let input = func|source = ref read|(value: s32) { (deref source)(value) }
    var pump  = Pump{read: input, write: write}
    keepsRead(ref pump)     // swc-expected-error {{strict_err_missing_clause}}
}

func keepsRead(pump: *Pump)
{
    g_Sink = pump.read     // swc-expected-error {{strict_err_missing_clause}}
}
