#global #[Swag.StrictSafety]
#global private

using Core, Core.Errors, Pixel

private func assertInvalidSourceOptions(options: SourceOptions)
{
    requireError(try Source.open(options), BadParameterError)
}

private func assertInvalidMonitorIndex(monitorIndex: u64)
{
    requireError(try Source.openMonitor(monitorIndex), BadParameterError)
}

private func assertInvalidMonitor(monitor: Env.Monitor)
{
    requireError(try Source.openMonitor(monitor), BadParameterError)
}

// Shared dimension validation rejects invalid values before opening a display or allocating a frame.
#test
{
    assertInvalidSourceOptions({0, 0, 0, 1, false})
    assertInvalidSourceOptions({0, 0, 1, 0, false})
    assertInvalidSourceOptions({0, 0, -1, 1, false})
    assertInvalidSourceOptions({0, 0, 1, -1, false})
    assertInvalidSourceOptions({0, 0, Swag.S32.Max, 1, false})
    expect validateSourceOptions({0, 0, Swag.S32.Max / 4, 1, false})

    assertInvalidMonitorIndex(Swag.U64.Max)
    assertInvalidMonitor({})
}

// QPC presentation stamps use the same microsecond scale as Core.Time.
#test
{
    Swag.require(qpcTicksToMicroseconds(0, 10_000_000) == 0)
    Swag.require(qpcTicksToMicroseconds(10_000_000, 10_000_000) == 1_000_000)
    Swag.require(qpcTicksToMicroseconds(15_000_000, 10_000_000) == 1_500_000)
    Swag.require(qpcTicksToMicroseconds(1, 10_000_000) == 0)
    Swag.require(qpcTicksToMicroseconds(1, 3) == 333_333)
    Swag.require(qpcTicksToMicroseconds(2, 3) == 666_666)
    Swag.require(qpcTicksToMicroseconds(1, 0) == 0)
}

// Frame age is absent until a fresh frame has been delivered.
#test
{
    Swag.require(frameAgeAt(100, 0) == 0)
    Swag.require(frameAgeAt(100, 40) == 60)
    Swag.require(frameAgeAt(100, 100) == 0)

    var source: Source
    Swag.require(source.frameAgeMicroseconds() == 0)
    source.lastFrameCaptureTime = Time.monotonicMicroseconds() - 60
    Swag.require(source.frameAgeMicroseconds() >= 60)
}

// A replacement image cannot reuse pixels retained for a different target.
#test
{
    var target = Image.create(8, 4, .BGRA8)
    var cached = Image.create(8, 4, .BGRA8)
    Slice.fill(target.pixels.toSlice(), 0x00_u8)
    Slice.fill(cached.pixels.toSlice(), 0x37_u8)
    var holder: FrameTarget
    holder.remember(ref target)

    Swag.require(holder.holds(ref target, 8, 4))
    Swag.require(not holder.update(ref target, cached.pixels.toSlice(), 8, 4, copyHeld: false))
    Swag.require(not Slice.equals(target.pixels.toSlice(), cached.pixels.toSlice()),
                 "an unchanged reusable target should remain untouched")

    target.pixels.clear()
    Swag.require(not target.isValid())
    Swag.require(holder.update(ref target, cached.pixels.toSlice(), 8, 4, copyHeld: false))
    Swag.require(target.isValid() and
                 Slice.equals(target.pixels.toSlice()[until cached.byteCount], cached.pixels.toSlice()),
                 "an invalid target should be rebuilt from the cached frame")

    Swag.require(holder.holds(ref target, 8, 4) and not holder.holds(ref target, 7, 4))

    var replacement = Image.create(8, 4, .BGRA8)
    Slice.fill(replacement.pixels.toSlice(), 0xAA_u8)
    Swag.require(not holder.holds(ref replacement, 8, 4))
    Swag.require(holder.update(ref replacement, cached.pixels.toSlice(), 8, 4, copyHeld: false))
    Swag.require(Slice.equals(replacement.pixels.toSlice()[until cached.byteCount], cached.pixels.toSlice()),
                 "a replacement target should receive the cached frame")

    // The frame moved to the replacement, and forgetting it makes every image stale.
    Swag.require(not holder.holds(ref target, 8, 4) and holder.holds(ref replacement, 8, 4))
    holder.forget()
    Swag.require(not holder.holds(ref replacement, 8, 4))
}

// Reset clears every source and native metric without opening a display.
#test
{
    var source: Source
    var native: NativeSource
    native.metrics = SourceMetrics{acquiredFrames: 1,
                                   unchangedFrames: 1,
                                   coalescedUpdates: 1,
                                   acquireMicroseconds: 1,
                                   maxAcquireMicroseconds: 1,
                                   changeDetectionMicroseconds: 1,
                                   readbackMicroseconds: 1,
                                   maxReadbackMicroseconds: 1,
                                   deferredReadbacks: 1,
                                   copyMicroseconds: 1,
                                   outputMicroseconds: 1,
                                   composeMicroseconds: 1,
                                   partialFrames: 1,
                                   multiRectFrames: 1,
                                   copiedPixels: 1,
                                   mirroredPixels: 1}
    source.sources.add(#move native)
    source.composeMicroseconds = 1
    source.mirroredPixels      = 1

    source.resetMetrics()
    let metrics = source.metrics()
    Swag.require(metrics.acquiredFrames == 0 and
                 metrics.unchangedFrames == 0 and
                 metrics.coalescedUpdates == 0 and
                 metrics.acquireMicroseconds == 0 and
                 metrics.maxAcquireMicroseconds == 0 and
                 metrics.changeDetectionMicroseconds == 0 and
                 metrics.readbackMicroseconds == 0 and
                 metrics.maxReadbackMicroseconds == 0 and
                 metrics.deferredReadbacks == 0 and
                 metrics.copyMicroseconds == 0 and
                 metrics.outputMicroseconds == 0 and
                 metrics.composeMicroseconds == 0 and
                 metrics.partialFrames == 0 and
                 metrics.multiRectFrames == 0 and
                 metrics.copiedPixels == 0 and
                 metrics.mirroredPixels == 0)
    #[Swag.Trusted("A move leaves its source as a default value, which is what this reads")]
    {
        Swag.require(native.metrics.mirroredPixels == 0)
    }
}
