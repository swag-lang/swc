#global #[Swag.StrictSafety]
#global private
using Core

// An object whose two fields show the same bytes goes in a call that takes it, keeps it or returns it. The object that comes out says nothing
// of the fields that went in, so the function that wrote them answers for it.

struct Cursor
{
    #[Swag.View]
    target: maybe *Array!{u8}
    #[Swag.View]
    seen: [..] const u8 = []
}

impl Cursor
{
    mtd push()->u64
        where ends .target.buffer
    {
        let list = .target
        if list
        {
            list.add(1)
        }

        return 0
    }

    mtd const count()->u64 => .seen.count
}

struct Secret
{
    private
    {
        #[Swag.View]
        target: maybe *Array!{u8}
        #[Swag.View]
        seen: [..] const u8 = []
    }
}

impl Secret
{
    internal mtd push()->u64
        where ends .target.buffer
    {
        let list = .target
        if list
        {
            list.add(1)
        }

        return 0
    }
}

// Wrong: `Own` takes the object.
func byOwn(list: *Array!{u8})->u64
    where ends list.buffer
{
    var own = Own!{Cursor}.create(Cursor{list, list.toSlice()})     // swc-expected-error {{strict_err_shared_argument}}
    return own.getMutable().push()
}

func byOwnOfVariable(list: *Array!{u8})->u64
    where ends list.buffer
{
    var cursor = Cursor{list, list.toSlice()}     // swc-expected-error {{strict_err_shared_argument}}
    var own    = Own!{Cursor}.create(#move cursor)
    return own.getMutable().push()
}

func byOwnOfSecret(list: *Array!{u8})->u64
    where ends list.buffer
{
    var own = Own!{Secret}.create(Secret{list, list.toSlice()})     // swc-expected-error {{strict_err_shared_argument}}
    return own.getMutable().push()
}

// Wrong: a function returns what it received.
func same(cursor: Cursor)->Cursor => cursor

func byPrivate(list: *Array!{u8})->u64
    where ends list.buffer
{
    var cursor = same(Cursor{list, list.toSlice()})     // swc-expected-error {{strict_err_shared_argument}}
    return cursor.push()
}

internal func again(cursor: Cursor)->Cursor
    where result from cursor
{
    return cursor
}

func byClause(list: *Array!{u8})->u64
    where ends list.buffer
{
    var cursor = again(Cursor{list, list.toSlice()})     // swc-expected-error {{strict_err_shared_argument}}
    return cursor.push()
}

// Right: the two fields show two lists.
func twoLists(list, other: *Array!{u8})->u64
    where ends list.buffer
{
    var own = Own!{Cursor}.create(Cursor{list, other.toSlice()})
    return own.getMutable().push()
}

func twoListsAgain(list, other: *Array!{u8})->u64
    where ends list.buffer
{
    var cursor = again(Cursor{list, other.toSlice()})
    return cursor.push()
}

// Right: a function that only reads the object keeps nothing of it.
func total(cursor: Cursor)->u64 => cursor.count()

func onlyRead(list: *Array!{u8})->u64
{
    let cursor = Cursor{list, list.toSlice()}
    return total(cursor) + cursor.count()
}
