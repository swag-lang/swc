#global #[Swag.StrictSafety]
#global private
using Core

// An object cannot be put inside itself: nobody would release it.

struct Wnd
{
    child: Own!{Wnd}
    value: u32
}

func throughAView()
{
    var root  = Own!{Wnd}.create(Wnd{value: 1})
    let inner = root.getMutable()
    inner.child = #move root     // swc-expected-error {{strict_err_ended_view}}
}

func throughAHandle(table: *HandleTable!{Wnd}, handle: Handle!{Wnd}, root: #move Own!{Wnd})
    where ends any Wnd.child
{
    if let inner = table.find(handle)
    {
        inner.child = #move root     // swc-expected-error {{strict_err_possible_circle}}
    }
}

struct Folder
{
    files: Array!{Own!{Page}}
}

struct Page
{
    folder: Own!{Folder}
    value:  u32
}

func throughTwoTypes(table: *HandleTable!{Folder}, handle: Handle!{Folder}, root: #move Own!{Page})
    where ends any Folder.files.buffer
{
    if let inner = table.find(handle)
    {
        inner.files.add(#move root)     // swc-expected-error {{strict_err_possible_circle}}
    }
}

// Right: a local that owns itself is not inside what it receives.
func intoALocal(root: #move Own!{Wnd})->Wnd
{
    var top = Wnd{value: 1}
    top.child = #move root
    return top
}
