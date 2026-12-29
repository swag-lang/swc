#global #[Swag.StrictSafety]
#global public
using Core

// A view that a field shows is read back through a region of its own, which has no word of the object that the function stored there. A call that
// receives it reads what this object shows, all the same.

struct Viewer
{
    #[Swag.View]
    seen: [..] const u32 = []
}

impl Viewer
{
    mtd first()->u32 => .seen.count != 0 ? .seen[0] : 0
}

struct Holder
{
    #[Swag.View]
    other: maybe *Viewer
}

func read(viewer: *Viewer)->u32 => viewer.seen.count != 0 ? viewer.seen[0] : 0

func readBeforeTheEnd(holder: *Holder, cmds: *Array!{u32}, viewer: *Viewer)->u32
    where holder keeps viewer
    where viewer keeps cmds
    where ends cmds
{
    viewer.seen = cmds.toSlice()
    holder.other = viewer
    let result = read(holder.other)
    cmds.add(1)
    return result
}

func passTheField(holder: *Holder, cmds: *Array!{u32}, viewer: *Viewer)->u32
    where holder keeps viewer
    where viewer keeps cmds
    where ends cmds
{
    viewer.seen = cmds.toSlice()
    holder.other = viewer
    cmds.add(1)
    return read(holder.other)     // swc-expected-error {{strict_err_ended_view}}
}

func passACopy(holder: *Holder, cmds: *Array!{u32}, viewer: *Viewer)->u32
    where holder keeps viewer
    where viewer keeps cmds
    where ends cmds
{
    viewer.seen = cmds.toSlice()
    holder.other = viewer
    cmds.add(1)
    let other = holder.other
    return read(other)     // swc-expected-error {{strict_err_ended_view}}
}

func callAMethod(holder: *Holder, cmds: *Array!{u32}, viewer: *Viewer)->u32
    where holder keeps viewer
    where viewer keeps cmds
    where ends cmds
{
    viewer.seen = cmds.toSlice()
    holder.other = viewer
    cmds.add(1)
    if let other = holder.other
    {
        return other.first()     // swc-expected-error {{strict_err_ended_view}}
    }

    return 0
}
