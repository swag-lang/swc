#global #[Swag.StrictSafety]
#global public
using Core

// The address that a lock has is what the system keeps of it: it never shows an object of the program.

struct Item
{
    id: u64
}

struct Store
{
    items: Array!{Item}
    gate:  Swag.RWLock
    more:  Swag.Condition
}

impl Store
{
    mtd find(id: u64)->maybe *Item
        where result from me
    {
        return id < .items.count ? .items.opIndexPtr(id) : null
    }

    mtd count()->u64 => .items.count

    mtd addTwice()
        where ends .items
    {
        let found = .find(0)
        .items.add(Item{id: 1})
        discard found     // swc-expected-error {{strict_err_ended_view}}
    }

    // Right: nothing reads the view after the call, and the store itself stays.
    mtd addNew()->u64
        where ends .items
    {
        if .find(0) != null
        {
            return 0
        }

        .items.add(Item{id: 1})
        return .count()
    }
}
