#global public

using Core, Core.Math

// Direction a pane of a split [[Prism.View]] looks from.
enum ViewPaneProjection
{
    Camera        // The requested camera, unchanged.
    Top           // Orthographic, from above.
    Front         // Orthographic, along -Z.
    Right         // Orthographic, from +X.
    Isometric     // Orthographic, equally inclined to the three axes.
}

// One pane of a split [[Prism.View]].
//
// The orthographic panes turn around the point the requested camera looks at, or the one
// [[Prism.View.setPanePivot]] names, and show the height the camera shows there, so that moving or
// zooming the camera moves every pane.
struct ViewPane
{
    public
    {
        region:     Vector4                // Left, top, width and height, as fractions of the frame.
        projection: ViewPaneProjection     // Where the pane looks from.
        wireframe:  bool                   // Whether the wireframe overlays of the split are drawn in it.
    }
}

impl View
{
    // Splits following frames into `panes`, drawn in one batch of the same world; an empty list
    // draws the requested camera over the whole frame again.
    //
    // `wireframe` lists the overlays drawn over the panes that ask for them. The view borrows
    // them as those of [[Prism.View.setOverlays]]. Picking answers in the first pane whose
    // projection is [[Prism.ViewPaneProjection.Camera]].
    mtd setPanes(panes: [..] const ViewPane, wireframe: [..] const IRenderOverlay = [])
        where ends .panes
        where ends .paneWireframes
    {
        Sync.scopedLock(ref .mutex)
        .panes.clear()
        .panes.add(panes)
        .paneWireframes.clear()
        .paneWireframes.add(wireframe)
        .panesSet = true
    }

    // Names the point the derived panes turn around, `distance` units in front of the requested
    // camera; zero is its target. A host that moves the target along the view axis, such as closer
    // to its eye to keep depth precision, keeps the point it orbits here.
    mtd setPanePivot(distance: f32)
    {
        Sync.scopedLock(ref .mutex)
        .panePivot = distance
    }
}

// Returns the camera of a pane, from the camera `main` of the request. The derived panes turn
// around the point `pivot` units in front of `main`, its target when zero.
func viewPaneCamera(main: OrbitCamera, projection: ViewPaneProjection, pivot: f32 = 0)->OrbitCamera
{
    let focus = pivot > 0 ? pivot : main.distance
    var result = main
    if pivot > 0
    {
        let forward = (main.target - main.position()).normalized()
        result.target = main.position() + forward * pivot
    }

    result.halfHeight = Math.max(main.halfHeightAt(focus), 1e-4)
    result.distance   = Math.max(focus, main.sceneRadius * 4)
    result.nearClip   = 0
    switch projection
    {
    case .Camera:
        return main
    case .Top:
        result.yaw   = {}
        result.pitch = Angle.fromDegrees(89)
    case .Front:
        result.yaw   = {}
        result.pitch = {}
    case .Right:
        result.yaw   = Angle.fromDegrees(90)
        result.pitch = {}
    case .Isometric:
        result.yaw   = Angle.fromDegrees(45)
        result.pitch = Angle.fromDegrees(35.264)
    }

    return result
}

// Returns the pixels of `pane` in a frame of `width` by `height`, one pixel inside its region on
// every side that another pane shares.
internal func viewPaneRegion(pane: ViewPane, width, height: u32)->PassRegion
{
    let left   = cast(u32, Math.clamp(pane.region.x, 0, 1) * cast(f32, width))
    let top    = cast(u32, Math.clamp(pane.region.y, 0, 1) * cast(f32, height))
    let right  = cast(u32, Math.clamp(pane.region.x + pane.region.z, 0, 1) * cast(f32, width))
    let bottom = cast(u32, Math.clamp(pane.region.y + pane.region.w, 0, 1) * cast(f32, height))
    let gapX   = left ? 1_u32 : 0_u32
    let gapY   = top ? 1_u32 : 0_u32
    return {
        x:      Math.min(left + gapX, width - 1),
        y:      Math.min(top + gapY, height - 1),
        width:  right > left + gapX ? right - left - gapX : 1,
        height: bottom > top + gapY ? bottom - top - gapY : 1}
}

// The pickable part of one published frame. A zero rectangle represents the full frame.
internal struct ViewPickRegion
{
    camera:   PassRegion
    noCamera: bool
}

internal func viewPickRegion(panes: [..] const ViewPane, width, height: u32)->ViewPickRegion
{
    for pane in panes where pane.projection == .Camera
    {
        return {camera: viewPaneRegion(pane, width, height)}
    }

    return {noCamera: panes.count != 0}
}

// The histories and targets of the panes of a view, kept between its frames on its thread.
internal struct ViewPaneDevice
{
    views:    Array!{RenderViewHandle}
    targets:  Array!{TargetHandle}
    sizes:    Array!{PassRegion}
    overlays: Array!{IRenderOverlay}     // Overlays of each pane, one list after the other.
}

internal impl ViewPaneDevice
{
    mtd release(renderer: *Renderer, device: IDevice)
    {
        for view in .views
        {
            renderer.destroyView(view)
        }

        for target in .targets
        {
            device.destroyTarget(target)
        }

        .views.clear()
        .targets.clear()
        .sizes.clear()
    }

    // Draws the panes of `frame` in one batch, then composes them into its target.
    mtd render(renderer: *Renderer,
               device: IDevice,
               world: *const RenderWorld,
               panes: [..] const ViewPane,
               wireframe: [..] const IRenderOverlay,
               frame: RenderView,
               width, height: u32,
               pivot: f32 = 0) fail
    {
        if .views.count != panes.count
        {
            .release(renderer, device)
            for _ in panes.count
            {
                .views.add(renderer.createView())
                .targets.add({})
                .sizes.add({})
            }
        }

        var draws:  Array!{RenderView}
        var layout: Array!{ViewComposition}
        var starts: Array!{u64}
        .overlays.clear()
        for pane in panes
        {
            starts.add(.overlays.count)
            .overlays.add(frame.overlays)
            if pane.wireframe
            {
                .overlays.add(wireframe)
            }
        }

        starts.add(.overlays.count)
        for pane, index in panes
        {
            let region = viewPaneRegion(pane, width, height)
            if .sizes[index].width != region.width or .sizes[index].height != region.height
            {
                device.destroyTarget(.targets[index])
                .targets[index] = {}
                .sizes[index]   = {}
                .targets[index] = try device.createTarget({width: region.width, height: region.height, sampled: true})
                .sizes[index]   = region
            }

            var draw = frame
            draw.view     = .views[index]
            draw.target   = .targets[index]
            draw.camera   = viewPaneCamera(frame.camera, pane.projection, pivot)
            draw.overlays = .overlays.toSlice()[starts[index] until starts[index + 1]]
            draws.add(draw)
            // A frame keeps its bottom row first, as the camera of each pane draws it.
            layout.add({source: .targets[index], region: {region.x, height - region.y - region.height, region.width, region.height}})
        }

        try renderer.renderViews(world, draws.toSlice())
        try renderer.composeViews(frame.target, layout.toSlice(), {0.02, 0.02, 0.02, 1})
    }
}
