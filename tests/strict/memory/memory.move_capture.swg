#global #[Swag.StrictSafety]
#global private
using Core

// A capture with '#move' ends the variable here, and the views of it.

struct Item
{
    value: u32
}

func readAfterItsMove() fail
{
    var item = Own!{Item}.create(Item{1})
    var group: Swag.TaskGroup
    group.spawn(func|#move item|() { discard item.get().value; })
    discard item.get().value     // swc-expected-error {{strict_err_moved_value}}
    try group.join()
}

func shownAfterItsMove() fail
{
    var name = String.from("a")
    let text = name.toString()
    var group: Swag.TaskGroup
    group.spawn(func|#move name|() { discard name.length; })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
    try group.join()
}

// A closure can be called again: what a capture owned as one object is then missing.
func movesItsObject()
{
    var item = Own!{Item}.create(Item{1})
    let take = func|#move item|()->u32
    {
        let taken = #move item     // swc-expected-error {{strict_err_moved_value}}
        return taken.get().value
    }

    discard take()
}

func viewOfItsCapture()
{
    var name = String.from("a")
    let take = func|#move name|()->u64
    {
        let text  = name.toString()
        let taken = #move name
        discard taken.length
        return text.count     // swc-expected-error {{strict_err_ended_view}}
    }

    discard take()
}

// Right: a text and a list that moved are empty, in the function and in the closure.
func emptyAfterItsMove() fail
{
    var name = String.from("a")
    var items: Array!{u32}
    items.add(1)
    var group: Swag.TaskGroup
    group.spawn(func|#move name, #move items|()
    {
        let text = #move name
        let list = #move items
        discard text.length + list.count
    })

    discard name.length + items.count
    try group.join()
}

// Right: the second call finds an empty text.
func calledTwice()
{
    var name = String.from("a")
    let take = func|#move name|()->u64
    {
        let taken = #move name
        return taken.length
    }

    discard take()
    discard take()
}
