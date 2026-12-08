#global if #os == Swag.TargetOs.Windows
#global internal

using Core, Pixel

impl PdfRasterJob
{
    private mtd dispatchOnExecutor()
    {
        let owner = unwrap .owner
        if not .executor.isStarted()
        {
            .executor.start()
        }

        .requestedEpoch = owner.deviceResets
        if not .workerContext.data or .workerEpoch != .requestedEpoch
        {
            var peer = catch owner.reserveSharedOffscreenContext() orelse RenderOglPeerContext{}
            .peer = #move peer
        }

        .dispatched = true
        let job = me
        .task.submit(func|job|() { job.runOnExecutor() }, executor: ref .executor)
    }

    private mtd closeExecutor()
    {
        if .executor.isStarted()
        {
            let job = me
            .task.submit(func|job|() { job.releaseWorkerContext() }, executor: ref .executor)
            .task.wait()
            .executor.close()
        }
    }

    private mtd runOnExecutor()
    {
        catch .rasterize()
        {
            .failed = true
            .releaseWorkerContext()
        }
    }

    private mtd releaseWorkerContext()
    {
        if .workerContext.data
        {
            let renderer: IRenderer = ref .workerRenderer
            renderer.deleteContext(ref .workerContext)
            Swag.drop(ref .workerRenderer, 1)
            Swag.init(ref .workerRenderer, 1)
        }
    }

    private mtd rasterize() fail
    {
        let request = ref .request
        let page    = ref .page!.page
        defer if not Swag.isCancelled()
        {
            .bytes = page.memoryUsage()
        }

        if Swag.isCancelled()
        {
            return
        }

        // The first fitted frame can flatten its shapes while the peer initializes its shaders.
        var preparation: Swag.TaskGroup
        if not request.tiled and page.parallelPrepareWorkers() > 1
        {
            let flatten = request.flatten
            preparation.spawn(func|page, flatten|() {
                if not Swag.isCancelled() { page.prepare(flatten) }
            })
        }

        if .workerContext.data and .workerEpoch != .requestedEpoch
        {
            .releaseWorkerContext()
        }

        let ogl = ref .workerRenderer
        let renderer: IRenderer = ogl
        if not .workerContext.data
        {
            .workerContext = catch ogl.openSharedOffscreenContext(ref .peer, request.width, request.height) orelse RenderContext{}
            .sharedContext = .workerContext.data != null
            if not .sharedContext
            {
                ogl.setOffscreen()
                .workerContext = try renderer.createContext(null, request.width, request.height)
            }

            .workerEpoch = .requestedEpoch
            renderer.begin(.workerContext)
            renderer.init()
        }
        else
        {
            .workerContext.width  = request.width
            .workerContext.height = request.height
            renderer.begin(.workerContext)
        }

        defer if not .sharedContext
        {
            .releaseWorkerContext()
        }

        defer renderer.end()
        preparation.wait()
        if Swag.isCancelled()
        {
            return
        }

        let shared = .sharedContext

        var fonts: Pdf.RenderFontCache
        fonts.reset(page.fonts.count)
        var textures: Array!{Texture}
        for ref item in page.items where item.kind == .Image or item.hasMask
        {
            textures.add({})
        }

        defer
        {
            for ref texture in textures
            {
                renderer.removeTexture(texture)
            }
        }

        let slots = textures.toSlice()
        let textureSource = func|renderer, slots|(item: *const Pdf.Item, index: u64)->Texture
        {
            let texture = ref slots[index]
            if not texture.isValid()
            {
                let image = item.kind == .Image ? (unwrap item.imageValue()) : ref item.maskImage
                deref texture = renderer.addImage(deref image)
            }

            return deref texture
        }

        var target: RenderTarget
        defer renderer.deleteRenderTarget(ref target)
        var cropped: RenderTarget
        defer renderer.deleteRenderTarget(ref cropped)
        var painter = Painter.create(renderer)
        painter.setContentScale(request.density)
        if request.tiled
        {
            var paintIndex: Pdf.TilePaintIndex
            var targets: Array!{*RenderTarget}
            defer
            {
                for owned in targets
                {
                    renderer.releaseRenderTarget(owned)
                }
            }

            painter.begin()
            for ref tile in .tiles
            {
                if Swag.isCancelled()
                {
                    painter.end()
                    return
                }

                let owned = renderer.acquireRenderTarget(request.width, request.height)
                targets.add(owned)
                if not owned.colorBuffer.isValid()
                {
                    painter.end()
                    .failed = true
                    return
                }

                try recordPdfTile(ref painter, owned, page, ref fonts, ref paintIndex, request.gridSize,
                                  tile.bounds, tile.column, tile.row, request.scale, request.flatten, textureSource,
                                  cancellable: true)
            }

            painter.end()
            if Swag.isCancelled()
            {
                return
            }

            try renderer.draw(ref painter)
            if shared and not ogl.waitForSharedDrawing()
            {
                .failed = not Swag.isCancelled()
                return
            }

            for ref tile, index in .tiles
            {
                if Swag.isCancelled()
                {
                    return
                }

                if shared
                {
                    tile.texture = ogl.takeSharedColorTexture(targets[index])
                    if not tile.texture.isValid()
                    {
                        .failed = true
                        return
                    }
                }
                else
                {
                    tile.image = renderer.readRenderTarget(targets[index], 0, 0, request.width, request.height)
                    if not tile.image.isValid()
                    {
                        .failed = true
                        return
                    }
                }
            }
        }
        else
        {
            target = renderer.createRenderTarget(request.width, request.height)
            if not target.colorBuffer.isValid()
            {
                .failed = true
                return
            }

            let pixels = request.pixels
            if shared
            {
                cropped = renderer.createRenderTarget(cast(s32, pixels.width), cast(s32, pixels.height))
                if not cropped.colorBuffer.isValid()
                {
                    .failed = true
                    return
                }
            }

            painter.begin()
            painter.bindRenderTarget(ref target)
            painter.setColorMaskFull()
            painter.clear(request.background)
            painter.setColorMaskColor()
            painter.setParams(request.params, PaintParams.Default & ~request.params)
            painter.setQuality(request.quality)
            painter.setTransform(request.base)
            var theme: Theme
            theme.colors.floating_Shadow          = request.shadow
            theme.metrics.floating_ShadowBlur     = request.shadowBlur
            theme.metrics.floating_ShadowOffsetY  = request.shadowOffset
            theme.drawFloatingShadow(ref painter, request.paper, 0)
            painter.fillRect(request.paper, Color.fromArgb(Argb.White))
            painter.drawRect(request.paper, request.border, 1)
            painter.pushClippingRect(request.paper)
            try Pdf.drawPageItems(ref painter, page, request.placement, request.scale * request.density,
                                  request.flatten, ref fonts, "", textureSource, textBoundsMode: .Record, cancellable: true)
            painter.popClippingRect()
            if shared and not painter.tryCopyTargetRegion(ref cropped, pixels)
            {
                .failed = true
                return
            }

            painter.unbindRenderTarget()
            painter.end()
            if Swag.isCancelled()
            {
                return
            }

            try renderer.draw(ref painter)
            if shared
            {
                if ogl.waitForSharedDrawing()
                {
                    .fittedTexture = ogl.takeSharedColorTexture(ref cropped)
                }

                .failed = not .fittedTexture.isValid() and not Swag.isCancelled()
            }
            else
            {
                .fitted = renderer.readRenderTarget(ref target, cast(s32, pixels.x), cast(s32, pixels.y),
                                                    cast(s32, pixels.width), cast(s32, pixels.height))
                .failed = not .fitted.isValid()
            }
        }
    }
}
