#global #[Swag.Proven(.BoundCheck)]
#global if #os == Swag.TargetOs.Windows
#global internal

using Core, Pixel

impl PdfRasterJob
{
    private mtd publishSharedTiles(fences: [..] RenderOglSharedFence)->bool
    {
        let published = .published.loadRelaxed()
        var ready     = published
        while ready < fences.count
        {
            let fence = ref fences[ready]
            let state = fence.poll()
            if state == .Pending
            {
                break
            }

            if state == .Failed
            {
                return false
            }

            fence.release()
            ready += 1
        }

        if ready > published
        {
            .published.storeRelease(ready)
        }

        return true
    }

    private mtd rasterizeTiles(ogl: *RenderOgl, renderer: IRenderer, painter: *Painter, page: *Pdf.Page, fonts: *Pdf.RenderFontCache, textures: Pdf.PageTextureSource) fail
    {
        let request = ref .request
        var paintIndex: Pdf.TilePaintIndex
        var fences:     Array!{RenderOglSharedFence}
        defer
        {
            for ref fence in fences
            {
                fence.release()
            }
        }

        for ref tile, index in .tiles
        {
            if Swag.isCancelled()
            {
                return
            }

            let target = renderer.acquireRenderTarget(request.width, request.height)
            defer renderer.releaseRenderTarget(target)
            if not target.colorBuffer.isValid()
            {
                .failed = true
                return
            }

            scope
            {
                painter.begin()
                defer painter.end()
                try recordPdfTile(painter, target, page, fonts, ref paintIndex, tile.bounds, tile.column, tile.row, request.scale, request.flatten, textures, cancellable: true)
            }

            if Swag.isCancelled()
            {
                return
            }

            // The previous draw can finish while this tile is recorded. Query the fence
            // here so the window timer only reads a count of completed tiles.
            if not .publishSharedTiles(fences.toSlice())
            {
                .failed = true
                return
            }

            try renderer.draw(painter)
            if .sharedContext
            {
                var fence = #move try ogl.createSharedDrawingFence()
                tile.texture = ogl.takeSharedColorTexture(target)
                .failed      = not tile.texture.isValid()
                if .failed
                {
                    fence.release()
                    return
                }

                if index == 0
                {
                    if not fence.wait()
                    {
                        fence.release()
                        .failed = not Swag.isCancelled()
                        return
                    }

                    fence.release()
                    .published.storeRelease(1)
                }

                fences.add(#move fence)
            }
            else
            {
                tile.image = renderer.readRenderTarget(target, 0, 0, request.width, request.height)
                .failed    = not tile.image.isValid()
                if .failed
                {
                    return
                }

                .published.storeRelease(index + 1)
            }

            // Text bounds recorded by the first tile seed the spatial index. Build it
            // after publishing that tile so the window can present it during the build.
            if index == 0 and not Swag.isCancelled() and .tiles.count > 1
            {
                paintIndex.build(page, fonts, request.gridSize, request.scale, request.density, PdfTileSide)
            }
        }

        if .published.loadRelaxed() < fences.count
        {
            if fences[fences.count - 1].wait()
            {
                .published.storeRelease(fences.count)
            }
            else
            {
                .failed = not Swag.isCancelled()
            }
        }
    }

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
            preparation.spawn(func|page, flatten|()
            {
                if not Swag.isCancelled()
                {
                    page.prepare(flatten)
                }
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

        let slots         = textures.toSlice()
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
            try .rasterizeTiles(ogl, renderer, ref painter, page, ref fonts, textureSource)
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
            theme.colors.floating_Shadow         = request.shadow
            theme.metrics.floating_ShadowBlur    = request.shadowBlur
            theme.metrics.floating_ShadowOffsetY = request.shadowOffset
            theme.drawFloatingShadow(ref painter, request.paper, 0)
            painter.fillRect(request.paper, Color.fromArgb(Argb.White))
            painter.drawRect(request.paper, request.border, 1)
            painter.pushClippingRect(request.paper)
            try Pdf.drawPageItems(ref painter,
                                  page,
                                  request.placement,
                                  request.scale * request.density,
                                  request.flatten,
                                  ref fonts,
                                  "",
                                  textureSource,
                                  textBoundsMode: .Record,
                                  cancellable: true)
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
                .fitted = renderer.readRenderTarget(ref target,
                                                    cast(s32, pixels.x),
                                                    cast(s32, pixels.y),
                                                    cast(s32, pixels.width),
                                                    cast(s32, pixels.height))
                .failed = not .fitted.isValid()
            }
        }
    }
}
