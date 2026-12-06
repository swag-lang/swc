#global if #command == Swag.CompilerCommand.Test
#global private

struct ResizeLayoutWnd
{
    using wnd: Wnd
    layouts:   u32
}

impl IWnd for ResizeLayoutWnd
{
    mtd impl onLayout()
    {
        .layouts += 1
    }
}

// Reapplying a stable size must not restart layout all the way to the surface root.
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    defer host.shutdown()
    let child = Wnd.create!{ResizeLayoutWnd}(ref host.root, null, {0, 0, 80, 40})
    host.pump()
    let baseline = child.layouts

    for 20
    {
        child.resize(80.2, 40.2)
        host.pump()
        Swag.require(child.layouts == baseline)
    }

    child.resize(100, 50)
    host.pump()
    Swag.require(child.layouts > baseline)
    Swag.require(child.preferredSize == Math.Point{100, 50})
    let resized = child.layouts

    // A container can arrange a different size without changing what the child prefers.
    child.resize(120, 60, computeLayout: false)
    Swag.require(child.preferredSize == Math.Point{100, 50})
    child.resize(120, 60)
    host.pump()
    Swag.require(child.layouts > resized)
    Swag.require(child.preferredSize == Math.Point{120, 60})
}

// Repeated changes to one deep leaf must settle in a single layout pass.
#[Swag.TestTag("stress")]
#test
{
    var host: Testing.HeadlessHost
    host.setup(240, 120)
    defer host.shutdown()

    var leaf   = Wnd.create!{ResizeLayoutWnd}(ref host.root)
    var parent = ref leaf.wnd
    for 127
    {
        leaf   = Wnd.create!{ResizeLayoutWnd}(parent)
        parent = ref leaf.wnd
    }

    host.pump()
    let layouts = leaf.layouts
    for 200_000
    {
        leaf.invalidateLayout()
    }

    host.pump()
    Swag.require(leaf.layouts == layouts + 1)

    let added = Wnd.create!{ResizeLayoutWnd}(ref leaf.wnd)
    host.pump()
    Swag.require(added.layouts == 1)
}
