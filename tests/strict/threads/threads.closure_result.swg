#global #[Swag.StrictSafety]
#global private
using Core

// A closure can return a view of what it captured or received. A task that has this view has the storage too.

struct Item
{
    name: String
}

func use(value: u8) { discard value; }

func clearsWhatItCaptured() fail
{
    var item  = Item{String.from("qr")}
    let read  = func|ref item|()->string { return item.name.toString(); }
    var shown = read()
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { if shown.count { use(shown[0]); } })
    item.name.clear()     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

func assignsWhatItCaptured() fail
{
    var item  = Item{String.from("qr")}
    let read  = func|ref item|()->string { return item.name.toString(); }
    var shown = read()
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { if shown.count { use(shown[0]); } })
    item = Item{String.from("st")}     // swc-expected-error {{strict_err_lent_storage}}
    try group.join()
}

// Right: the task has ended.
func clearsAfterTheJoin() fail
{
    var item  = Item{String.from("qr")}
    let read  = func|ref item|()->string { return item.name.toString(); }
    var shown = read()
    var group: Swag.TaskGroup
    group.spawn(func|shown|() { if shown.count { use(shown[0]); } })
    try group.join()
    item.name.clear()
}

// Right: the number shows nothing.
func givesANumber() fail
{
    var item  = Item{String.from("qr")}
    let read  = func|ref item|()->u64 { return item.name.toString().count; }
    let count = read()
    var group: Swag.TaskGroup
    group.spawn(func|count|() { use(cast(u8, count)); })
    item.name.clear()
    try group.join()
}
