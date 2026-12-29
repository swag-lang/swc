#global if #os == Swag.TargetOs.Windows

using Core, Core.Errors, Pixel, Win32, Win32.Gdi32

private const MaxSplitRects = 8_u32

// Longest wait for the first presented frame of a new duplication, in microseconds.
private const FirstFrameWaitMicroseconds = 1_000_000_u64

#[Swag.Inline]
internal func copyMappedBgraRows(destinationBottomRow: [*] u8, destinationStride: u64, sourceTopRow: [*] const u8, sourceStride: u64, rowBytes: u64, rowCount: u64)
{
    if rowBytes * rowCount < 8 * 1_048_576
    {
        for row in rowCount
        {
            Memory.copy(destinationBottomRow - row * destinationStride,
                        sourceTopRow + row * sourceStride,
                        rowBytes)
        }

        return
    }

    let rowsPerChunk = Math.max(1_u64, 1_048_576 / rowBytes)
    let chunkCount   = (rowCount + rowsPerChunk - 1) / rowsPerChunk
    parallel for |destinationBottomRow, destinationStride, sourceTopRow,
        sourceStride, rowBytes, rowCount, rowsPerChunk| chunk in chunkCount
    {
        let first = chunk * rowsPerChunk
        let last  = Math.min(rowCount, first + rowsPerChunk)
        for row in first until last
        {
            Memory.copy(destinationBottomRow - row * destinationStride,
                        sourceTopRow + row * sourceStride,
                        rowBytes)
        }
    }
}

private struct ChangedBounds
{
    known:        bool
    changed:      bool
    bounds:       RECT
    rectCount:    u32
    copiedPixels: u64
}

// One more reference of each part of a graphics device, which a new source receives and releases.
// The pointers travel as numbers, so that the new source does not show the one that gave them.
struct DeviceReferences
{
    device:  u64
    context: u64
    adapter: u64
}

// One DXGI duplication and a staging texture for an area on a single output.
#[Swag.NoCopy]
struct NativeSource
{
    options:                      SourceOptions
    device:                       maybe *ID3D11Device
    context:                      maybe *ID3D11DeviceContext
    adapter:                      maybe *IDXGIAdapter
    output:                       maybe *IDXGIOutput
    output1:                      maybe *IDXGIOutput1
    duplication:                  maybe *IDXGIOutputDuplication
    staging:                      maybe *ID3D11Texture2D
    outputBounds:                 RECT
    hasLast:                      bool
    dirtyRects:                   Array!{RECT}
    moveRects:                    Array!{DXGI_OUTDUPL_MOVE_RECT}
    changedRects:                 Array!{RECT}
    updatedBounds:                RECT
    lastPresentationMicroseconds: u64
    pendingResource:              maybe *IDXGIResource
    pendingTexture:               maybe *ID3D11Texture2D
    pendingLeft:                  u32
    pendingTop:                   u32
    pendingRight:                 u32
    pendingBottom:                u32
    pendingSubmitMicroseconds:    u64
    pendingWaitMicroseconds:      u64
    pendingMultiRect:             bool
    pendingFlushed:               bool
    pending:                      bool
    metrics:                      SourceMetrics
}

impl NativeSource
{
    mtd abortGrab()
    {
        if not .pending
        {
            return
        }

        release(.pendingTexture)
        release(.pendingResource)
        let duplication = unwrap .duplication
        discard duplication.lpVtbl.ReleaseFrame(duplication)
        .pendingTexture          = null
        .pendingResource         = null
        .pendingWaitMicroseconds = 0
        .pendingFlushed          = false
        .pending                 = false
    }

    mtd flushReadback()
    {
        if .pending
        {
            let context = unwrap .context
            let start   = Time.monotonicMicroseconds()
            context.lpVtbl.Flush(context)
            .pendingSubmitMicroseconds += Time.monotonicMicroseconds() - start
            .pendingFlushed = true
        }
    }

    private mtd includeChangedRect(changed: *ChangedBounds, rect: RECT, captureX, captureY: s32)
    {
        let left   = Math.max(rect.left, captureX)
        let top    = Math.max(rect.top, captureY)
        let right  = Math.min(rect.right, captureX + .options.width)
        let bottom = Math.min(rect.bottom, captureY + .options.height)
        if right <= left or bottom <= top
        {
            return
        }

        changed.rectCount += 1
        if changed.rectCount <= MaxSplitRects
        {
            .changedRects.add(RECT{left - captureX, top - captureY,
                                   right - captureX, bottom - captureY})
            changed.copiedPixels += cast(u64, right - left) * cast(u64, bottom - top)
        }

        if not changed.changed
        {
            changed.bounds = RECT{left - captureX, top - captureY,
                                  right - captureX, bottom - captureY}
            changed.changed = true
        }
        else
        {
            changed.bounds.left   = Math.min(changed.bounds.left, left - captureX)
            changed.bounds.top    = Math.min(changed.bounds.top, top - captureY)
            changed.bounds.right  = Math.max(changed.bounds.right, right - captureX)
            changed.bounds.bottom = Math.max(changed.bounds.bottom, bottom - captureY)
        }
    }

    // The acquired texture already contains moved pixels at their destination. Treat both
    // destination and dirty rectangles as regions to read from that final texture.
    private mtd changedBounds(duplication: *IDXGIOutputDuplication, metadataSize: u32, captureX, captureY: s32)->ChangedBounds
    {
        var result: #returntype
        .changedRects.clear()
        if not metadataSize or metadataSize > 1_048_576
        {
            return result
        }

        .dirtyRects.resize(cast(u64, metadataSize) / #sizeof(RECT) + 1)
        .moveRects.resize(cast(u64, metadataSize) / #sizeof(DXGI_OUTDUPL_MOVE_RECT) + 1)
        var used: u32
        let moves = duplication.lpVtbl.GetFrameMoveRects(duplication,
                                                         cast(u32, .moveRects.count * #sizeof(DXGI_OUTDUPL_MOVE_RECT)),
                                                         ref .moveRects[0],
                                                         ref used)
        if moves < 0 or used % #sizeof(DXGI_OUTDUPL_MOVE_RECT)
        {
            return result
        }

        for index in cast(u64, used / #sizeof(DXGI_OUTDUPL_MOVE_RECT))
        {
            .includeChangedRect(ref result, .moveRects[index].DestinationRect, captureX, captureY)
        }

        used = 0
        let dirty = duplication.lpVtbl.GetFrameDirtyRects(duplication,
                                                          cast(u32, .dirtyRects.count * #sizeof(RECT)),
                                                          ref .dirtyRects[0],
                                                          ref used)
        if dirty < 0 or used % #sizeof(RECT)
        {
            return ChangedBounds{}
        }

        for index in cast(u64, used / #sizeof(RECT))
        {
            .includeChangedRect(ref result, .dirtyRects[index], captureX, captureY)
        }

        result.known = true
        return result
    }

    private func release(raw: maybe *void)
    {
        if raw
        {
            let unknown = cast(*IUnknown, raw)
            discard unknown.lpVtbl.Release(unknown)
        }
    }

    func open(options: SourceOptions, shared: DeviceReferences = {})->NativeSource fail
    {
        var result: #returntype
        result.options = options
        if shared.device
        {
            result.device  = cast(maybe *ID3D11Device, shared.device)
            result.context = cast(maybe *ID3D11DeviceContext, shared.context)
            result.adapter = cast(maybe *IDXGIAdapter, shared.adapter)
        }
        else
        {
            let hr = D3D11CreateDevice(null, D3D_DRIVER_TYPE_HARDWARE, null, D3D11_CREATE_DEVICE_BGRA_SUPPORT, null, 0, D3D11_SDK_VERSION, ref result.device, null, ref result.context)
            if hr < 0
            {
                fail SystemError{"cannot create screen capture graphics device", errorID: cast(u64, cast #bit (u32, hr))}
            }

            let device        = unwrap result.device
            let deviceUnknown = cast(*IUnknown, cast(*void, device))
            var rawDevice: LPVOID
            let deviceId      = IID_IDXGIDevice
            var statusDevice  = deviceUnknown.lpVtbl.QueryInterface(deviceUnknown, ref deviceId, ref rawDevice)
            if statusDevice < 0
            {
                fail SystemError{"cannot query screen capture display device", errorID: cast(u64, cast #bit (u32, statusDevice))}
            }

            let displayDevice = cast(*IDXGIDevice, unwrap rawDevice)
            defer release(displayDevice)
            statusDevice = displayDevice.lpVtbl.GetAdapter(displayDevice, ref result.adapter)
            if statusDevice < 0
            {
                fail SystemError{"cannot find screen capture display adapter", errorID: cast(u64, cast #bit (u32, statusDevice))}
            }
        }

        let device  = unwrap result.device
        let unknown = cast(*IUnknown, cast(*void, device))
        var raw:    LPVOID
        let adapter = unwrap result.adapter
        var status: HRESULT
        let right   = cast(s64, options.x) + options.width
        let bottom  = cast(s64, options.y) + options.height
        var index:  u32
        var found   = false
        while not found
        {
            var candidate: maybe *IDXGIOutput
            status = adapter.lpVtbl.EnumOutputs(adapter, index, ref candidate)
            if status == DXGI_ERROR_NOT_FOUND
            {
                break
            }

            if status < 0
            {
                fail SystemError{"cannot enumerate screen capture outputs", errorID: cast(u64, cast #bit (u32, status))}
            }

            let output = unwrap candidate
            var desc: DXGI_OUTPUT_DESC
            status = output.lpVtbl.GetDesc(output, ref desc)
            if status < 0
            {
                release(output)
                fail SystemError{"cannot read screen capture output geometry", errorID: cast(u64, cast #bit (u32, status))}
            }

            if desc.AttachedToDesktop and
               desc.Rotation == 1 and
               options.x >= desc.DesktopCoordinates.left and
               options.y >= desc.DesktopCoordinates.top and
               right <= desc.DesktopCoordinates.right and
               bottom <= desc.DesktopCoordinates.bottom
            {
                result.output       = output
                result.outputBounds = desc.DesktopCoordinates
                found               = true
            }
            else
            {
                release(output)
            }

            index += 1
        }

        if not found
        {
            fail UnsupportedFormatError{"screen capture area is not inside one unrotated display"}
        }

        let output = unwrap result.output
        raw = null
        let outputId      = IID_IDXGIOutput1
        let outputUnknown = cast(*IUnknown, cast(*void, output))
        status = outputUnknown.lpVtbl.QueryInterface(outputUnknown, ref outputId, ref raw)
        if status < 0
        {
            fail SystemError{"cannot query desktop duplication output", errorID: cast(u64, cast #bit (u32, status))}
        }

        result.output1 = cast(*IDXGIOutput1, unwrap raw)
        let output1 = result.output1
        status = output1.lpVtbl.DuplicateOutput(output1, unknown, ref result.duplication)
        if status < 0
        {
            fail SystemError{"cannot duplicate desktop output", errorID: cast(u64, cast #bit (u32, status))}
        }

        let textureDesc = D3D11_TEXTURE2D_DESC{
            cast(u32, options.width), cast(u32, options.height), 1, 1,
            DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC{1, 0},
            D3D11_USAGE_STAGING, 0, D3D11_CPU_ACCESS_READ, 0}
        status = device.lpVtbl.CreateTexture2D(device, ref textureDesc, null, ref result.staging)
        if status < 0
        {
            fail SystemError{"cannot create screen capture readback texture", errorID: cast(u64, cast #bit (u32, status))}
        }

        return result
    }

    // Takes the references of the device that another source receives.
    mtd retainDevice()->DeviceReferences
    {
        for raw in [cast(*void, unwrap .device), cast(*void, unwrap .context), cast(*void, unwrap .adapter)]
        {
            let unknown = cast(*IUnknown, raw)
            discard unknown.lpVtbl.AddRef(unknown)
        }

        return {cast(u64, .device), cast(u64, .context), cast(u64, .adapter)}
    }

    // Starts GPU readback without waiting for the mapped pixels.
    mtd beginGrab()->bool fail
    {
        Swag.assert(not .pending)
        .updatedBounds    = RECT{}
        .pendingMultiRect = false
        .pendingFlushed   = false
        if not .duplication
        {
            fail SystemError{"screen capture output was lost"}
        }

        let duplication  = .duplication
        var info:     DXGI_OUTDUPL_FRAME_INFO
        var resource: maybe *IDXGIResource
        let acquireStart = Time.monotonicMicroseconds()
        var status       = duplication.lpVtbl.AcquireNextFrame(duplication, .hasLast ? 0 : 1000, ref info, ref resource)

        // A new duplication can first hand over a surface the desktop was never presented to: its
        // present time is zero and its pixels are empty. That is not the first picture, and taking
        // it would open every capture on black; wait for a presented frame instead.
        while not .hasLast and
              (status == DXGI_ERROR_WAIT_TIMEOUT or (status >= 0 and info.LastPresentTime == 0)) and
              Time.monotonicMicroseconds() - acquireStart < FirstFrameWaitMicroseconds
        {
            if status >= 0
            {
                release(resource)
                resource = null
                discard duplication.lpVtbl.ReleaseFrame(duplication)
            }

            status = duplication.lpVtbl.AcquireNextFrame(duplication, 100, ref info, ref resource)
        }

        if status >= 0 and not .hasLast and info.LastPresentTime == 0
        {
            release(resource)
            discard duplication.lpVtbl.ReleaseFrame(duplication)
            fail SystemError{"screen capture did not provide an initial frame"}
        }

        let acquireDuration = Time.monotonicMicroseconds() - acquireStart
        .metrics.acquireMicroseconds    += acquireDuration
        .metrics.maxAcquireMicroseconds = Math.max(.metrics.maxAcquireMicroseconds, acquireDuration)
        if status == DXGI_ERROR_WAIT_TIMEOUT
        {
            .metrics.unchangedFrames += 1
            if not .hasLast
            {
                fail SystemError{"screen capture did not provide an initial frame"}
            }

            return false
        }

        if status < 0
        {
            fail SystemError{"screen capture output was lost", errorID: cast(u64, cast #bit (u32, status))}
        }

        if info.LastPresentTime > 0
        {
            .lastPresentationMicroseconds = qpcTicksToMicroseconds(cast(u64, info.LastPresentTime),
                                                                   Time.monotonicFrequency())
        }

        .pending         = true
        .pendingResource = resource
        let frameResource = unwrap resource
        if info.LastPresentTime == 0 and .hasLast
        {
            .metrics.unchangedFrames += 1

            // A pointer-only update does not change desktop pixels.
            .abortGrab()
            return false
        }

        .metrics.acquiredFrames += 1
        if .hasLast and info.AccumulatedFrames > 1
        {
            .metrics.coalescedUpdates += cast(u64, info.AccumulatedFrames - 1)
        }

        let x              = cast(u32, .options.x - .outputBounds.left)
        let y              = cast(u32, .options.y - .outputBounds.top)
        var copyLeft       = 0_u32
        var copyTop        = 0_u32
        var copyRight      = cast(u32, .options.width)
        var copyBottom     = cast(u32, .options.height)
        let outputWidth    = cast(u64, .outputBounds.right - .outputBounds.left)
        let outputHeight   = cast(u64, .outputBounds.bottom - .outputBounds.top)
        let selectedPixels = cast(u64, .options.width) * cast(u64, .options.height)

        // Small cropped staging textures mapped more slowly with partial GPU writes on this
        // device. Restrict metadata updates to selections covering most of an output.
        if .hasLast and selectedPixels * 4 >= outputWidth * outputHeight * 3
        {
            let detectionStart = Time.monotonicMicroseconds()
            let changed        = .changedBounds(duplication, info.TotalMetadataBufferSize, cast(s32, x), cast(s32, y))
            .metrics.changeDetectionMicroseconds += Time.monotonicMicroseconds() - detectionStart
            if changed.known
            {
                if not changed.changed
                {
                    .metrics.unchangedFrames += 1
                    .abortGrab()
                    return false
                }

                copyLeft   = cast(u32, changed.bounds.left)
                copyTop    = cast(u32, changed.bounds.top)
                copyRight  = cast(u32, changed.bounds.right)
                copyBottom = cast(u32, changed.bounds.bottom)
                let unionPixels = cast(u64, copyRight - copyLeft) * (copyBottom - copyTop)

                // Several GPU copy commands pay off only when they avoid most of the union.
                .pendingMultiRect = changed.rectCount > 1 and
                                    changed.rectCount <= MaxSplitRects and
                                    changed.copiedPixels < unionPixels / 2
                if copyLeft or
                   copyTop or
                   copyRight != cast(u32, .options.width) or
                   copyBottom != cast(u32, .options.height)
                {
                    .metrics.partialFrames += 1
                }
            }
        }

        var raw: LPVOID
        let textureId = IID_ID3D11Texture2D
        let unknown   = cast(*IUnknown, cast(*void, frameResource))
        let queried   = unknown.lpVtbl.QueryInterface(unknown, ref textureId, ref raw)
        if queried < 0
        {
            .abortGrab()
            fail SystemError{"screen capture frame is not a texture", errorID: cast(u64, cast #bit (u32, queried))}
        }

        let texture = cast(*ID3D11Texture2D, unwrap raw)
        .pendingTexture = texture

        let box = D3D11_BOX{x + copyLeft, y + copyTop, 0,
                            x + copyRight, y + copyBottom, 1}
        let context        = unwrap .context
        let staging        = unwrap .staging
        let submitStart    = Time.monotonicMicroseconds()
        let targetResource = cast(*ID3D11Resource, cast(*void, staging))
        let sourceResource = cast(*ID3D11Resource, cast(*void, texture))
        if .pendingMultiRect
        {
            for rect in .changedRects
            {
                let part = D3D11_BOX{x + cast(u32, rect.left), y + cast(u32, rect.top), 0,
                                     x + cast(u32, rect.right), y + cast(u32, rect.bottom), 1}
                context.lpVtbl.CopySubresourceRegion(context, targetResource, 0, cast(u32, rect.left), cast(u32, rect.top), 0, sourceResource, 0, ref part)
            }
        }
        else
        {
            context.lpVtbl.CopySubresourceRegion(context, targetResource, 0, copyLeft, copyTop, 0, sourceResource, 0, ref box)
        }

        .pendingSubmitMicroseconds = Time.monotonicMicroseconds() - submitStart
        .pendingLeft   = copyLeft
        .pendingTop    = copyTop
        .pendingRight  = copyRight
        .pendingBottom = copyBottom
        return true
    }

    // Maps an earlier GPU copy and writes it into the composed bottom-up image.
    mtd finishGrab(target: *Image, destinationX: u64, destinationBottom: u64, allowDeferred: bool)->bool fail
    {
        Swag.assert(.pending)
        let context       = unwrap .context
        let staging       = unwrap .staging
        var mapped:    D3D11_MAPPED_SUBRESOURCE
        let readbackStart = Time.monotonicMicroseconds()
        let resource      = cast(*ID3D11Resource, cast(*void, staging))
        var mapStatus: HRESULT
        if allowDeferred and .hasLast
        {
            let deadline = readbackStart + 12_000
            for
            {
                mapStatus = context.lpVtbl.Map(context, resource, 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, ref mapped)
                if mapStatus != DXGI_ERROR_WAS_STILL_DRAWING or
                   Time.monotonicMicroseconds() >= deadline
                {
                    break
                }

                Threading.Thread.sleep(1_ms)
            }

            if mapStatus == DXGI_ERROR_WAS_STILL_DRAWING
            {
                .pendingWaitMicroseconds   += Time.monotonicMicroseconds() - readbackStart
                .metrics.deferredReadbacks += 1
                return false
            }
        }
        else
        {
            mapStatus = context.lpVtbl.Map(context, resource, 0, D3D11_MAP_READ, 0, ref mapped)
        }

        if mapStatus < 0
        {
            .abortGrab()
            fail SystemError{"cannot read screen capture frame", errorID: cast(u64, cast #bit (u32, mapStatus))}
        }

        defer .abortGrab()
        let readbackDuration = .pendingSubmitMicroseconds + .pendingWaitMicroseconds +
                               Time.monotonicMicroseconds() - readbackStart
        .metrics.readbackMicroseconds    += readbackDuration
        .metrics.maxReadbackMicroseconds = Math.max(.metrics.maxReadbackMicroseconds, readbackDuration)
        defer context.lpVtbl.Unmap(context, cast(*ID3D11Resource, cast(*void, staging)), 0)

        let copyStart = Time.monotonicMicroseconds()
        if .pendingMultiRect
        {
            for rect in .changedRects
            {
                .copyMappedRect(target, ref mapped, destinationX, destinationBottom, rect)
            }

            .metrics.multiRectFrames += 1
        }
        else
        {
            .copyMappedRect(target,
                            ref mapped,
                            destinationX,
                            destinationBottom,
                            RECT{cast(s32, .pendingLeft), cast(s32, .pendingTop),
                                 cast(s32, .pendingRight), cast(s32, .pendingBottom)})
        }

        .metrics.copyMicroseconds += Time.monotonicMicroseconds() - copyStart
        .updatedBounds = RECT{cast(s32, .pendingLeft), cast(s32, .pendingTop),
                              cast(s32, .pendingRight), cast(s32, .pendingBottom)}
        .hasLast = true
        return true
    }

    mtd copyMappedRect(target: *Image, mapped: *const D3D11_MAPPED_SUBRESOURCE, destinationX, destinationBottom: u64, rect: RECT)
    {
        let rowBytes             = cast(u64, rect.right - rect.left) * 4
        let source               = cast([*] const u8, unwrap mapped.pData)
        let destination          = target.pixels.storage()
        let destinationStride    = cast(u64, target.rowStride)
        let sourceTopRow         = source + cast(u64, rect.top) * mapped.RowPitch + cast(u64, rect.left) * 4
        let destinationBottomRow = destination +
                                   (destinationBottom + cast(u64, .options.height) - 1 - cast(u64, rect.top)) * destinationStride +
                                   (destinationX + cast(u64, rect.left)) * 4
        copyMappedBgraRows(destinationBottomRow, destinationStride, sourceTopRow, cast(u64, mapped.RowPitch), rowBytes, cast(u64, rect.bottom - rect.top))
        .metrics.copiedPixels += cast(u64, rect.right - rect.left) * cast(u64, rect.bottom - rect.top)
    }

    mtd reopen(shared: DeviceReferences = {}) fail
    {
        let options = .options

        // DXGI permits only one duplication of a given output in this process.
        .opDrop()
        var replacement = try NativeSource.open(options, shared)
        Core.swap(me, ref replacement)
    }

    mtd opDrop()
    {
        .abortGrab()
        release(.staging)
        .staging = null
        release(.duplication)
        .duplication = null
        release(.output1)
        .output1 = null
        release(.output)
        .output = null
        release(.adapter)
        .adapter = null
        release(.context)
        .context = null
        release(.device)
        .device = null
    }
}

impl Source
{
    private mtd closeCursorOverlay()
    {
        if .cursorDC and .cursorOldBitmap
        {
            discard Gdi32.SelectObject(.cursorDC, .cursorOldBitmap)
        }

        if .cursorBitmap
        {
            discard catch Gdi32.DeleteObject(cast(Gdi32.HGDIOBJ, .cursorBitmap))
        }

        if .cursorDC
        {
            discard catch Gdi32.DeleteDC(.cursorDC)
        }

        .cursorPixels    = null
        .cursorOldBitmap = null
        .cursorBitmap    = null
        .cursorDC        = null
        .cursorRenderedPixels.clear()
        .cursorRenderedLeft   = 0
        .cursorRenderedTop    = 0
        .cursorRenderedRight  = 0
        .cursorRenderedBottom = 0
        .cursorOutput.forget()
    }

    private mtd ensureCursorOverlay() fail
    {
        if .cursorDC
        {
            return
        }

        catch
        {
            var info: Gdi32.BITMAPINFO
            info.bmiHeader.biSize        = #sizeof(Gdi32.BITMAPINFOHEADER)
            info.bmiHeader.biWidth       = .options.width
            info.bmiHeader.biHeight      = .options.height
            info.bmiHeader.biPlanes      = 1
            info.bmiHeader.biBitCount    = 32
            info.bmiHeader.biCompression = Gdi32.BI_RGB
            .cursorDC                    = try Gdi32.CreateCompatibleDC(null)
            .cursorBitmap                = try Gdi32.CreateDIBSection(null, ref info, Gdi32.DIB_RGB_COLORS, ref .cursorPixels, null, 0)
            if not .cursorPixels
            {
                fail Swag.SystemError{"cannot allocate screen cursor image"}
            }

            .cursorOldBitmap = Gdi32.SelectObject(.cursorDC, cast(Gdi32.HGDIOBJ, .cursorBitmap))
            if not .cursorOldBitmap
            {
                fail Swag.SystemError{"cannot select screen cursor image"}
            }
        } as e
        {
            .closeCursorOverlay()
            fail e
        }
    }

    private mtd drawCursorIcon(cursor: *const CURSORINFO)->RECT fail
    {
        var result:   RECT
        var iconInfo: ICONINFO
        catch GetIconInfo(cast(HICON, cursor.hCursor), ref iconInfo)
        {
            return result
        }

        defer
        {
            if iconInfo.hbmMask
            {
                discard catch Gdi32.DeleteObject(cast(Gdi32.HGDIOBJ, iconInfo.hbmMask))
            }

            if iconInfo.hbmColor
            {
                discard catch Gdi32.DeleteObject(cast(Gdi32.HGDIOBJ, iconInfo.hbmColor))
            }
        }

        let iconBitmap = iconInfo.hbmColor ? iconInfo.hbmColor : iconInfo.hbmMask
        if not iconBitmap
        {
            return result
        }

        var bitmap: Gdi32.BITMAP
        try Gdi32.GetObjectW(cast(Win32.HANDLE, iconBitmap), #sizeof(bitmap), ref bitmap)
        let iconHeight = iconInfo.hbmColor ? bitmap.bmHeight : bitmap.bmHeight / 2
        if bitmap.bmWidth <= 0 or iconHeight <= 0
        {
            return result
        }

        let iconLeft = cast(s64, cursor.ptScreenPos.x) - cast(s64, .options.x) - cast(s64, iconInfo.xHotspot)
        let iconTop  = cast(s64, cursor.ptScreenPos.y) - cast(s64, .options.y) - cast(s64, iconInfo.yHotspot)
        let left     = Math.max(0_s64, iconLeft)
        let top      = Math.max(0_s64, iconTop)
        let right    = Math.min(cast(s64, .options.width), iconLeft + cast(s64, bitmap.bmWidth))
        let bottom   = Math.min(cast(s64, .options.height), iconTop + cast(s64, iconHeight))
        if right <= left or bottom <= top
        {
            return result
        }

        if not DrawIconEx(.cursorDC, cast(s32, iconLeft), cast(s32, iconTop), cast(HICON, cursor.hCursor), 0, 0, 0, null, DI_NORMAL)
        {
            fail Swag.SystemError{"cannot draw the screen cursor"}
        }

        if not Gdi32.GdiFlush()
        {
            fail Swag.SystemError{"cannot finish drawing the screen cursor"}
        }

        for row in cast(u64, top) until cast(u64, bottom)
        {
            let offset = (cast(u64, .options.height) - row - 1) * cast(u64, .options.width) * 4 +
                         cast(u64, left) * 4 + 3
            for column in cast(u64, right - left)
            {
                cast([*] u8, unwrap .cursorPixels)[offset + column * 4] = 255
            }
        }

        result = RECT{cast(s32, left), cast(s32, top), cast(s32, right), cast(s32, bottom)}
        return result
    }

    private mtd drawCursor()->bool fail
    {
        try .ensureCursorOverlay()
        Memory.copy(unwrap .cursorPixels, .composed.pixels.storage(), .composed.byteCount)
        let awareness = SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE)
        defer discard SetThreadDpiAwarenessContext(awareness)
        var cursor: CURSORINFO
        cursor.cbSize = #sizeof(CURSORINFO)
        var bounds: RECT
        if GetCursorInfo(ref cursor) and (cursor.flags & CURSOR_SHOWING) and cursor.hCursor
        {
            bounds = try .drawCursorIcon(ref cursor)
        }

        var changed = bounds.left != .cursorRenderedLeft or
                      bounds.top != .cursorRenderedTop or
                      bounds.right != .cursorRenderedRight or
                      bounds.bottom != .cursorRenderedBottom
        let rowBytes      = cast(u64, bounds.right - bounds.left) * 4
        let rows          = cast(u64, bounds.bottom - bounds.top)
        let renderedBytes = rowBytes * rows
        if .cursorRenderedPixels.count != renderedBytes
        {
            changed = true
        }

        if not changed
        {
            let source = cast([*] u8, .cursorPixels)
            for row in rows
            {
                let offset = (cast(u64, .options.height) - cast(u64, bounds.top) - row - 1) *
                             cast(u64, .options.width) * 4 + cast(u64, bounds.left) * 4
                if Memory.compare(source + offset, .cursorRenderedPixels.storage() + row * rowBytes, rowBytes) != 0
                {
                    changed = true
                    break
                }
            }
        }

        .cursorRenderedPixels.resize(renderedBytes)
        .cursorRenderedLeft   = bounds.left
        .cursorRenderedTop    = bounds.top
        .cursorRenderedRight  = bounds.right
        .cursorRenderedBottom = bounds.bottom
        if renderedBytes
        {
            let source = cast([*] u8, .cursorPixels)
            for row in rows
            {
                let offset = (cast(u64, .options.height) - cast(u64, bounds.top) - row - 1) *
                             cast(u64, .options.width) * 4 + cast(u64, bounds.left) * 4
                Memory.copy(.cursorRenderedPixels.storage() + row * rowBytes, source + offset, rowBytes)
            }
        }

        return changed
    }

    mtd mirrorRect(target: *Image, native: *const NativeSource, x, bottom: u64, bounds: RECT)
    {
        let rowBytes = cast(u64, bounds.right - bounds.left) * 4
        let left     = x + cast(u64, bounds.left)
        let stride   = cast(u64, target.rowStride)
        for row in cast(u64, bounds.top) until cast(u64, bounds.bottom)
        {
            let offset = (bottom + cast(u64, native.options.height) - 1 - row) * stride + left * 4
            Memory.copy(target.pixels.storage() + offset,
                        .composed.pixels.storage() + offset,
                        rowBytes)
        }

        .mirroredPixels += cast(u64, bounds.right - bounds.left) * cast(u64, bounds.bottom - bounds.top)
    }

    // Composes the area from every display it covers and copies it to `target` when it changed, or
    // when `copyUnchanged` asks for it.
    private mtd grabDisplays(target: *Image, copyUnchanged, updateChangedOnly: bool)->bool fail
    {
        let width  = .options.width
        let height = .options.height
        let first  = not hasCaptureLayout(ref .composed, width, height)
        if first
        {
            .composed = Image.create(width, height, .BGRA8)
            Memory.set(.composed.pixels.storage(), 0, .composed.byteCount)
        }

        // A failed grab leaves the caller's image incomplete, so it holds no frame until this one ends.
        let incremental = updateChangedOnly and not copyUnchanged and not .options.includeCursor
        let mirroring   = incremental and not first and .mirror.holds(target, width, height)
        .mirror.forget()
        let fresh = try .grabWindows(target, mirroring, not copyUnchanged)
        if .options.includeCursor
        {
            return try .outputWithCursor(target, fresh, copyUnchanged)
        }

        if not mirroring
        {
            let composeStart = Time.monotonicMicroseconds()
            if not .output.update(target, .composed.pixels.toSlice(), width, height, fresh or copyUnchanged)
            {
                return false
            }

            .composeMicroseconds += Time.monotonicMicroseconds() - composeStart
        }

        if incremental
        {
            .mirror.remember(target)
        }

        if fresh
        {
            .lastFrameCaptureTime = Time.monotonicMicroseconds()
        }

        return fresh
    }

    // Copies the composed frame and the current cursor to `target`, and returns whether either changed.
    private mtd outputWithCursor(target: *Image, desktopChanged, copyUnchanged: bool)->bool fail
    {
        let cursorChanged = try .drawCursor()
        let fresh         = desktopChanged or cursorChanged
        let outputStart   = Time.monotonicMicroseconds()
        if .cursorOutput.update(target,
                                Swag.makeSlice(cast([*] const u8, unwrap .cursorPixels), .composed.byteCount),
                                .options.width,
                                .options.height,
                                fresh or copyUnchanged)
        {
            .composeMicroseconds += Time.monotonicMicroseconds() - outputStart
        }

        if fresh
        {
            .lastFrameCaptureTime = Time.monotonicMicroseconds()
        }

        return fresh
    }

    // Queue each output's GPU copy before any map waits for pixels on the CPU.
    mtd grabWindows(target: *Image, mirroring, allowDeferred: bool)->bool fail
    {
        var fresh = false
        catch
        {
            for beginIndex in .sources.count
            {
                let native = ref .sources[beginIndex]
                if native.pending
                {
                    continue
                }

                discard try native.beginGrab()
            }

            if .sources.count > 1 or allowDeferred
            {
                for flushIndex in .sources.count
                {
                    let native = ref .sources[flushIndex]
                    if not native.pending or native.pendingFlushed
                    {
                        continue
                    }

                    native.flushReadback()
                    for markIndex in flushIndex + 1 until .sources.count
                    {
                        let later = ref .sources[markIndex]
                        if later.pending and later.context == native.context
                        {
                            later.pendingFlushed = true
                        }
                    }
                }
            }

            for finishIndex in .sources.count
            {
                let native = ref .sources[finishIndex]
                if not native.pending
                {
                    continue
                }

                let x      = cast(u64, native.options.x - .options.x)
                let bottom = cast(u64, .options.height - (native.options.y - .options.y) - native.options.height)
                if not try native.finishGrab(ref .composed, x, bottom, allowDeferred)
                {
                    continue
                }

                fresh = true
                .lastFramePresentationTime = Math.max(.lastFramePresentationTime,
                                                      native.lastPresentationMicroseconds)
                if mirroring
                {
                    let mirrorStart = Time.monotonicMicroseconds()
                    if native.pendingMultiRect
                    {
                        for rect in native.changedRects
                        {
                            .mirrorRect(target, native, x, bottom, rect)
                        }
                    }
                    else
                    {
                        .mirrorRect(target, native, x, bottom, native.updatedBounds)
                    }

                    .composeMicroseconds += Time.monotonicMicroseconds() - mirrorStart
                }
            }
        } as e
        {
            for abortIndex in .sources.count
            {
                .sources[abortIndex].abortGrab()
            }

            fail e
        }

        return fresh
    }
}
