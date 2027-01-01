#global public

using Core, Core.Math

// Direction a renderedView of a split [[Prism.View]] looks from.
enum RenderViewProjection
{
    Camera        // The requested camera, unchanged.
    Top           // Orthographic, from above.
    Front         // Orthographic, along -Z.
    Right         // Orthographic, from +X.
    Isometric     // Orthographic, equally inclined to the three axes.
}

// One renderedView of a split [[Prism.View]].
//
// The orthographic renderedViews turn around the point the requested camera looks at, or the one
// [[Prism.View.setRenderViewPivot]] names, and show the height the camera shows there, so that moving or
// zooming the camera moves every renderedView.
struct RenderViewConfig
{
    public
    {
        region:     Vector4                // Left, top, width and height, as fractions of the frame.
        projection: RenderViewProjection     // Where the renderedView looks from.
        camera:     OrbitCamera            // Camera of this rendered view, or one derived from the main camera.
        hasCamera:  bool                   // Whether `camera` replaces the camera derived from the main view.
        settings:   RenderSettings = HighQualitySettings // Settings of this rendered view when `hasSettings` is true.
        hasSettings: bool                  // Whether this rendered view uses its own `settings`.
        overlaysVisible: bool = true       // Whether overlays and HUD are drawn over this rendered view.
        hudVisible: bool = true            // Whether the renderer HUD is drawn over this rendered view.
    }
}

impl View
{
    // Splits following frames into `renderedViews`, drawn in one batch of the same world; an empty list
    // draws the requested camera over the whole frame again. Picking answers in the first renderedView whose
    // projection is [[Prism.RenderViewProjection.Camera]].
    mtd setRenderedViews(renderedViews: [..] const RenderViewConfig)
        where ends .renderViews
    {
        Sync.scopedLock(ref .mutex)
        .renderViews.clear()
        .renderViews.add(renderedViews)
        .renderViewsSet = true
        .renderOverlaysVisible = true
    }

    // Cleans one or more rendered views in the current layout. Indices are one-based; an
    // unsplit view has index 1. The input is validated completely before any view changes.
    mtd cleanRender(request: CleanRenderArguments)->bool fail
    {
        var selected: Array!{u32}
        let all = request.all or (request.view == 0 and request.views.isEmpty())
        if request.view and not request.views.isEmpty() or request.all and (request.view or not request.views.isEmpty())
        {
            fail Errors.BadParameterError{"Choose one rendered view, a list of rendered views, or all rendered views"}
        }

        if request.view
        {
            selected.add(request.view)
        }
        else if not request.views.isEmpty()
        {
            for value in Tokenize.split(request.views.toString(), ','_u8)
            {
                let index = try StrConv.toU32(value)
                if not index or selected.contains(index)
                {
                    fail Errors.BadParameterError{"Rendered view numbers must be positive and unique"}
                }

                selected.add(index)
            }
        }

        var allSelected = false
        scope
        {
            Sync.scopedLock(ref .mutex)
            let count = .renderViews.isEmpty() ? 1 : .renderViews.count
            if all
            {
                for index in 1 to count
                {
                    selected.add(cast(u32, index))
                }
            }

            for index in selected where index > count
            {
                fail Errors.BadParameterError{Errors.mkString(Format.toString("Rendered view % does not exist", index))}
            }

            if .renderViews.isEmpty()
            {
                .settings = HighQualitySettings
                .renderOverlaysVisible = false
                allSelected = true
            }
            else
            {
                for index in selected
                {
                    .renderViews[index - 1].settings = HighQualitySettings
                    .renderViews[index - 1].hasSettings = true
                    .renderViews[index - 1].overlaysVisible = false
                    .renderViews[index - 1].hudVisible = false
                }

                allSelected = selected.count == count
                if allSelected
                {
                    .settings = HighQualitySettings
                }
            }

            .renderViewsSet = not .renderViews.isEmpty()
        }

        if allSelected
        {
            .setHud(ViewHud{visible: false})
        }

        return allSelected
    }

    // Names the point the derived renderedViews turn around, `distance` units in front of the requested
    // camera; zero is its target. A host that moves the target along the view axis, such as closer
    // to its eye to keep depth precision, keeps the point it orbits here.
    mtd setRenderViewPivot(distance: f32)
    {
        Sync.scopedLock(ref .mutex)
        .renderViewPivot = distance
    }
}

func renderViewConfigCamera(renderedView: RenderViewConfig, main: OrbitCamera, pivot: f32 = 0)->OrbitCamera
{
    if renderedView.hasCamera
    {
        return renderedView.camera
    }

    return renderViewCamera(main, renderedView.projection, pivot)
}

// Returns the camera of a renderedView, from the camera `main` of the request. The derived renderedViews turn
// around the point `pivot` units in front of `main`, its target when zero.
func renderViewCamera(main: OrbitCamera, projection: RenderViewProjection, pivot: f32 = 0)->OrbitCamera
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

// Returns the pixels of `renderedView` in a frame of `width` by `height`, one pixel inside its region on
// every side that another renderedView shares.
internal func renderViewRegion(renderedView: RenderViewConfig, width, height: u32)->PassRegion
{
    let left   = cast(u32, Math.clamp(renderedView.region.x, 0, 1) * cast(f32, width))
    let top    = cast(u32, Math.clamp(renderedView.region.y, 0, 1) * cast(f32, height))
    let right  = cast(u32, Math.clamp(renderedView.region.x + renderedView.region.z, 0, 1) * cast(f32, width))
    let bottom = cast(u32, Math.clamp(renderedView.region.y + renderedView.region.w, 0, 1) * cast(f32, height))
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

internal func viewPickRegion(renderedViews: [..] const RenderViewConfig, width, height: u32)->ViewPickRegion
{
    for renderedView in renderedViews where renderedView.projection == .Camera
    {
        return {camera: renderViewRegion(renderedView, width, height)}
    }

    return {noCamera: renderedViews.count != 0}
}

// The histories and targets of the renderedViews of a view, kept between its frames on its thread.
internal struct RenderedViewsDevice
{
    views:    Array!{RenderViewHandle}
    targets:  Array!{TargetHandle}
    sizes:    Array!{PassRegion}
}

internal impl RenderedViewsDevice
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

    // Draws the renderedViews of `frame` in one batch, then composes them into its target.
    mtd render(renderer: *Renderer,
               device: IDevice,
               world: *const RenderWorld,
               renderedViews: [..] const RenderViewConfig,
               frame: RenderView,
               hudOverlay: IRenderOverlay,
               showHud: bool,
               width, height: u32,
               pivot: f32 = 0) fail
    {
        if .views.count != renderedViews.count
        {
            .release(renderer, device)
            for _ in renderedViews.count
            {
                .views.add(renderer.createView())
                .targets.add({})
                .sizes.add({})
            }
        }

        var draws:  Array!{RenderView}
        var layout: Array!{ViewComposition}
        var renderedViewOverlays: Array!{Array!{IRenderOverlay}}
        for renderedView, index in renderedViews
        {
            let region = renderViewRegion(renderedView, width, height)
            if .sizes[index].width != region.width or .sizes[index].height != region.height
            {
                device.destroyTarget(.targets[index])
                .targets[index] = {}
                .sizes[index]   = {}
                .targets[index] = try device.createTarget({width: region.width, height: region.height, sampled: true})
                .sizes[index]   = region
            }

            var draw = frame
            draw.view   = .views[index]
            draw.target = .targets[index]
            draw.camera = renderViewConfigCamera(renderedView, frame.camera, pivot)
            if renderedView.hasSettings
            {
                draw.settings = renderedView.settings
            }

            if not renderedView.overlaysVisible
            {
                draw.overlays = []
            }

            if renderedView.hudVisible and showHud
            {
                var overlays: Array!{IRenderOverlay}
                if renderedView.overlaysVisible
                {
                    overlays.add(frame.overlays)
                }

                overlays.add(hudOverlay)
                renderedViewOverlays.add(#move overlays)
                let overlayOwner = renderedViewOverlays.backPtr()
                draw.overlays = overlayOwner.toSlice()
            }
            else if not renderedView.overlaysVisible
            {
                var overlays: Array!{IRenderOverlay}
                renderedViewOverlays.add(#move overlays)
                let overlayOwner = renderedViewOverlays.backPtr()
                draw.overlays = overlayOwner.toSlice()
            }

            draws.add(draw)
            // A frame keeps its bottom row first, as the camera of each renderedView draws it.
            layout.add({source: .targets[index], region: {region.x, height - region.y - region.height, region.width, region.height}})
        }

        try renderer.renderViews(world, draws.toSlice())
        try renderer.composeViews(frame.target, layout.toSlice(), {0.02, 0.02, 0.02, 1})
    }
}
