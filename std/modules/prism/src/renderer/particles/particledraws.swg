#global internal

using Core, Core.Math

struct ParticleRecord
{
    sphere: Vector4
    color:  Vector4
    effect: Vector4
}

#assert(#sizeof(ParticleRecord) == 48)

// Only ribbons need the two extra records, stored after the sorted draw records.
private struct ParticleRibbonSegment
{
    start: ParticleRecord
    end:   ParticleRecord
    side:  ParticleRecord
}

struct ParticleDraws
{
    keys:        [..] const u64 = []
    first:       u32
    entry:       u32
    ribbonCount: u32
    paneMasks:   GraphResource
    pipeline:    PipelineHandle
    depth:       GraphResource
    region:      TransmissionRegion
}

impl ParticleDraws
{
    const MinPaneSegments = 256_u32

    mtd const record(commands: *CommandList, constants: ForwardConstants, first, end: u64)
        where ends commands.commands
    {
        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.draw(cast(u32, end - first) * 6, (.first + cast(u32, first)) * 6)
    }
}

struct ParticleUpload
{
    buffer:     BufferHandle
    descriptor: Descriptor
    capacity:   u64
}

impl ParticleUpload
{
    mtd create(device: IDevice, count: u64) fail
    {
        let capacity = Math.max(256_u64, 1_u64 << (64 - Math.leadingZeros(count - 1)))
        .buffer = try device.createBuffer({size: capacity * #sizeof(ParticleRecord), usage: .Storage, memory: .Upload}, [])
        defer #fail .release(device)
        .descriptor = try device.createBufferDescriptor(.buffer, 0, 0)
        .capacity   = capacity
    }

    mtd release(device: IDevice)
    {
        if .descriptor.index
        {
            device.destroyDescriptor(.descriptor)
        }

        if .buffer.isValid()
        {
            device.destroyBuffer(.buffer)
        }

        deref me = {}
    }
}

impl Renderer
{
    // Compacts visible sprites and ribbon segments in depth order for all glass layers.
    mtd prepareParticleDraws(d: *ViewDraw, keys: *Array!{u64})->ParticleDraws fail
        where ends keys
    {
        let sprites = d.request.particles
        let trails  = d.request.particleTrails
        if not sprites.count and not trails.count
        {
            return {}
        }

        let forward = (d.camera.target - d.eye).normalized()
        var bounds: Bounds
        for ref sprite, index in sprites where sprite.color.w > 0
        {
            let radius = sprite.radius
            let extent = Vector3{radius, radius, radius}
            if d.cameraFrame.planes.classify({center: sprite.position, extent: extent}) == .Outside
            {
                continue
            }

            bounds.add(sprite.position - extent)
            bounds.add(sprite.position + extent)
            let distance = (sprite.position - d.eye).dot(forward)
            keys.add((cast(u64, ~orderedBits(distance)) << 32) | index)
        }

        var ribbons: Array!{ParticleRibbonSegment}
        if trails.count
        {
            let view = d.cameraFrame.view.m
            let right = Vector3{view[0, 0], view[1, 0], view[2, 0]}
            for ref trail in trails where trail.points.count >= 2
            {
                collectRibbon(trail, d, forward, right, sprites.count, ref ribbons, keys, ref bounds)
            }
        }

        if keys.isEmpty()
        {
            return {}
        }

        keys.sort()
        let uploads = ref .viewState.particleUploads
        if uploads.count <= d.slot
        {
            uploads.resize(d.slot + 1)
        }

        let upload = ref uploads[d.slot]
        let recordCount = keys.count + 2 * ribbons.count
        if upload.capacity < recordCount
        {
            upload.release(.device)
            try upload.create(.device, recordCount)
        }

        var bytes   = try .device.mapBuffer(upload.buffer)
        let records = cast([*] ParticleRecord, bytes.buffer)
        for key, index in keys.toSlice()
        {
            let source = key & DrawIndexMask
            if source < sprites.count
            {
                let sprite = ref sprites[source]
                records[index] = {{sprite.position.x, sprite.position.y, sprite.position.z, sprite.radius},
                                  sprite.color, {sprite.emission, sprite.softDistance, 0, 0}}
            }
            else
            {
                let ribbon = ref ribbons[source - sprites.count]
                let tail   = keys.count + 2 * (source - sprites.count)
                records[index]          = ribbon.start
                records[index].effect.z = cast(f32, tail)
                records[tail]           = ribbon.end
                records[tail + 1]       = ribbon.side
            }
        }

        try .device.flushBuffer(upload.buffer, 0, recordCount * #sizeof(ParticleRecord))
        let projected = OccludedDrawBounds.of(WorldBox.from(bounds), Matrix4x4.createIdentity(), d.frame.viewProjection)
        let region    = projected.nearest <= 0 ? TransmissionRegion.full(d.width, d.height)
                        : TransmissionRegion.projected(projected.low, projected.high, d.width, d.height)
        return {keys: keys.toSlice(), entry: upload.descriptor.index, ribbonCount: cast(u32, ribbons.count), depth: d.gbuffer, region: region}
    }
}

// Consecutive coincident points have no segment. Look past them when forming a shared join.
private func nextRibbonPoint(points: [..] const ParticleTrailPoint, index: u64)->u64
{
    var next = index + 1
    while next < points.count and points[next].position == points[index].position
    {
        next += 1
    }

    return next
}

private func ribbonSide(direction, toward, fallback: Vector3)->Vector3
{
    let side = toward.cross(direction)
    let square = side.lengthSquared()
    return square > 1e-12 and Math.isFinite(square) ? side / Math.sqrt(square) : fallback
}

private func ribbonOffset(point: *const ParticleTrailPoint, incoming, outgoing: Vector3, d: *const ViewDraw, forward, right: Vector3)->Vector3
{
    let toward = d.camera.isOrthographic() ? -forward : (d.eye - point.position).normalizedOrZero()
    let before = ribbonSide(incoming, toward, right)
    let after  = ribbonSide(outgoing, toward, before)
    let join   = before + after
    if join.lengthSquared() < 1e-6
    {
        return after * point.radius
    }

    let miter = join.normalized()
    return miter * (point.radius / Math.max(miter.dot(after), 0.5))
}

private func collectRibbon(strip: *const ParticleTrailStrip, d: *const ViewDraw, forward, right: Vector3, spriteCount: u64,
                           ribbons: *Array!{ParticleRibbonSegment}, keys: *Array!{u64}, bounds: *Bounds)
    where ends ribbons
    where ends keys
    where ends bounds
{
    let points = strip.points
    var first  = 0_u64
    var next   = nextRibbonPoint(points, first)
    if next == points.count
    {
        return
    }

    var incoming = points[next].position - points[first].position
    var startSide = ribbonOffset(ref points[first], incoming, incoming, d, forward, right)
    while next < points.count
    {
        let following = nextRibbonPoint(points, next)
        let outgoing  = following < points.count ? points[following].position - points[next].position : incoming
        let endSide   = ribbonOffset(ref points[next], incoming, outgoing, d, forward, right)
        let start = ref points[first]
        let end   = ref points[next]
        if start.color.w > 0 or end.color.w > 0
        {
            var segmentBounds: Bounds
            segmentBounds.add(start.position - startSide)
            segmentBounds.add(start.position + startSide)
            segmentBounds.add(end.position - endSide)
            segmentBounds.add(end.position + endSide)
            let box = WorldBox.from(segmentBounds)
            if d.cameraFrame.planes.classify(box) != .Outside
            {
                let center = start.position * 0.5 + end.position * 0.5
                let distance = (center - d.eye).dot(forward)
                keys.add((cast(u64, ~orderedBits(distance)) << 32) | (spriteCount + ribbons.count))
                ribbons.add({start: {{start.position.x, start.position.y, start.position.z, 0}, start.color,
                                    {strip.emission, strip.softDistance, 0, 0}},
                             end: {{end.position.x, end.position.y, end.position.z, 0}, end.color,
                                   {startSide.x, startSide.y, startSide.z, 0}},
                             side: {sphere: {endSide.x, endSide.y, endSide.z, 0}}})
                bounds.add(segmentBounds)
            }
        }

        startSide = endSide
        incoming  = outgoing
        first     = next
        next      = following
    }
}
