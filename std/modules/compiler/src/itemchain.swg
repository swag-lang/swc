#global #[Swag.StrictSafety]
#global internal

using Core

// Lists the numbers of items of an array that form a chain: each one has the number of the next in `next`.
//
// A walk reads what comes after an item before it gives this item, and what the code between two items adds at the start of the
// list is not seen.
struct ItemChain!{T}
{
    #[Swag.View]
    items: *const Array!{T}
    first: u32     // Or `NoValue`
}

impl ItemChain
{
    #[Swag.Macro]
    mtd const opVisit!{ptr: bool}(stmt: #code(item: u32))
        when not ptr
    {
        scope(Up)
        {
            var at = .first
            while at != NoValue
            {
                let current = at
                at = .items[current].next
                scope(Down)
                {
                    #inject(stmt, item = current, break = break to Up, continue = break to Down)
                }
            }
        }
    }
}

// Returns the chain of `items` that starts at `first`, which is `NoValue` when it is empty.
func chainOf!{T}(items: *const Array!{T}, first: u32)->ItemChain!{T}
    where result from items => {items, first}
