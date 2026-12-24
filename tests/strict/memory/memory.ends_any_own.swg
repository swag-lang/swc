#global #[Swag.StrictSafety]
#global public
using Core

// A function repeats `ends any` only when others can show the objects that its call ends. What hangs from a variable of the function
// that nobody else reaches ends with no need to say it, and its views end all the same.

struct Item
{
    name: String
}

struct Pool
{
    owners: Array!{Own!{Item}}
    table:  HandleTable!{Item}
}

impl Pool
{
    mtd create(name: string)->Handle!{Item}
        where ends me
    {
        var own    = Own!{Item}.create(Item{String.from(name)})
        let handle = .table.add(own.getMutable())
        .owners.add(#move own)
        return handle
    }

    mtd const find(handle: Handle!{Item})->maybe *Item => .table.find(handle)

    mtd share(item: *Item)->Handle!{Item}
        where ends .table
        where result from nothing => .table.add(item)

    mtd release(handle: Handle!{Item})
        where ends me
        where ends any Item
    {
        discard .table.remove(handle)
        .owners.clear()
    }
}

struct Holder
{
    #[Swag.View]
    pool: maybe *Pool
}

struct House
{
    pool: Pool
}

// Right: nobody else has the pool.
func usesItsOwn()
{
    var pool: Pool
    let handle = pool.create("a")
    pool.release(handle)
}

// Right: the same through a view that stays here, and with something that has no item.
func usesItsOwnView(name: string)
{
    var pool: Pool
    let handle = pool.create(name)
    let view   = ref pool
    view.release(handle)
}

// The function has a view itself.
func readsAfter()
{
    var pool: Pool
    let handle = pool.create("a")
    let item   = pool.find(handle)
    pool.release(handle)
    if item     // swc-expected-error {{strict_err_ended_view}}
    {
        discard item.name.length
    }
}

func releasesAParameter(pool: *Pool, handle: Handle!{Item})
    where ends pool
{
    pool.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
}

func releasesAField(house: *House, handle: Handle!{Item})
    where ends house
{
    house.pool.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
}

// The local is what the parameter shows.
func releasesThroughAHolder(holder: *const Holder, handle: Handle!{Item})
{
    let copy = deref holder
    if copy.pool
    {
        copy.pool.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
    }
}

// The parameter keeps the local.
func keepsItsPool(holder: *Holder)
{
    var pool: Pool
    let handle = pool.create("a")
    holder.pool = ref pool     // swc-expected-error {{strict_err_escaping_view}}
    pool.release(handle)
}

// An item of the caller is in the table of the local pool.
func sharesAnItem(item: *Item)
{
    var pool: Pool
    let handle = pool.share(item)
    pool.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
}

// One of the two pools belongs to the caller.
func releasesOneOfTwo(other: *Pool, handle: Handle!{Item}, isOther: bool)
    where ends other
{
    var pool: Pool
    let view = isOther ? other : ref pool
    view.release(handle)     // swc-expected-error {{strict_err_missing_clause}}
}
