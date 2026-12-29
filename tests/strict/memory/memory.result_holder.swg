#global #[Swag.StrictSafety]
#global public
using Core

// What a call finds in a window can be in the object behind its interface, which has no type here. The end of a content ends only
// what the type of this content can own. That the found object has a list of the ended type does not put it in this content.
interface INotify
{
    mtd notify()
}

struct Skin
{
    sizes: Array!{u32}
    size:  u32
}

struct SkinRef
{
    #[Swag.View]
    skin: *Skin
}

struct Board
{
    list: Array!{u32}
}

struct Shelf
{
    list:  Array!{u32}
    skins: Array!{Skin}
}

struct Window
{
    #[Swag.View]
    style:  maybe *SkinRef
    notify: maybe INotify
}

internal func skinOf(of: *Window)->*Skin => of.style!.skin

internal func paint(skin: *Skin, on: *Board)
    where ends on.list
{
    on.list.add(skin.size)
}

internal func paintShelf(skin: *Skin, on: *Shelf)
    where ends on.skins
{
    on.skins.clear()
    on.list.add(skin.size)
}

// Right: the list of the board only has numbers, which are no skin.
func board(window: *Window, on: *Board)
    where ends on.list
{
    paint(skinOf(window), on)
}

func shelf(window: *Window, on: *Shelf)
    where ends on.skins
    where ends on.list
{
    paintShelf(skinOf(window), on)     // swc-expected-error {{strict_err_shared_argument}}
}
