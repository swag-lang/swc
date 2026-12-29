#global #[Swag.StrictSafety]
#global public
using Core

// What a call finds in a window can be in the object behind its interface, which has no type here. The end of a content ends only
// what the type of this content can own.
interface INotify
{
    mtd notify()
}

struct Skin
{
    size: u32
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
    where ends on
{
    on.list.add(skin.size)
}

internal func paintShelf(skin: *Skin, on: *Shelf)
    where ends on
{
    on.list.add(skin.size)
}

func board(window: *Window, on: *Board)
    where ends on
{
    paint(skinOf(window), on)
}

func shelf(window: *Window, on: *Shelf)
    where ends on
{
    paintShelf(skinOf(window), on)     // swc-expected-error {{strict_err_shared_argument}}
}
