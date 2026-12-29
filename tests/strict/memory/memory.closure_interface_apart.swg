#global #[Swag.StrictSafety]
#global public
using Core

// The object of an interface that a closure captured by value has no type, so that only the variable that was captured tells where it is.
// When the body reads it after a call that ends what another captured variable owns, the closure says that the two are apart, and the
// function that makes it proves this, as for an argument of a call.

interface ISource
{
    mtd value()->u64
}

struct Item
{
    number: u64
}

impl ISource for Item
{
    mtd impl value()->u64 => .number
}

func read(source: ISource)->u64 => source.value()

// Wrong: the object is an item of the list that the closure fills.
func itemOfTheList()
{
    var list: Array!{Item}
    list.add({})
    let source: ISource = ref list[0]
    let run = func|ref list, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        discard read(source)
        list.add({})
        discard read(source)
    }

    run()     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the same through another function, which gives the interface.
func first(list: *Array!{Item})->ISource
    where result from list
{
    return ref list[0]
}

func itemThatAFunctionGave()
{
    var list: Array!{Item}
    list.add({})
    let source = first(ref list)
    let run    = func|ref list, source|()     // swc-expected-error {{strict_err_shared_capture}}
    {
        list.add({})
        discard read(source)
    }

    run()     // swc-expected-error {{strict_err_shared_argument}}
}

func runs(body: func||())
{
    body()
}

// Wrong: the same for a closure that is made where it is given.
func itemGivenToACall()
{
    var list: Array!{Item}
    list.add({})
    let source: ISource = ref list[0]
    runs(func|ref list, source|()     // swc-expected-error {{strict_err_shared_argument}} swc-expected-error {{strict_err_shared_capture}}
    {
        list.add({})
        discard read(source)
    })
}

// Right: the object is not in the list.
func besideTheList()
{
    var item: Item
    var list: Array!{Item}
    let source: ISource = ref item
    let run = func|ref list, source|()
    {
        discard read(source)
        list.add({})
        discard read(source)
    }

    run()
}

// Right: two parameters are apart, as each call proves.
func fromACaller(source: ISource, count: u64)->u64
{
    var lists: [4] Array!{u8}
    var total: u64
    let run = func|ref lists, ref total, source, count|()
    {
        for _ in count
        {
            total += read(source)
            lists[0].add(1_u8)
        }
    }

    run()
    return total
}
