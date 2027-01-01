#global public

using Core, Core.Math

// Names a light of a [[Prism.RenderWorld]]; the zero value names nothing.
//
// A handle stays valid until its light is removed. The slot is then reused by a later light
// under another generation, so the old handle never names the new light.
struct LightHandle
{
    public
    {
        slot:       u32     // Index of the light in the world's light array.
        generation: u32     // Use count of the slot, zero for no light.
    }
}

impl LightHandle
{
    // Reports whether the handle names a light, live or removed since.
    mtd const isValid()->bool => .generation != 0
}

// One light in world space, as the renderer evaluates it.
//
// Lights are stored as one array of these records, in slot order, so light culling walks them in
// order and the GPU copy is a direct conversion of the array.
internal struct RenderLight
{
    position:        Vector3     // Center of a point, spot or area light.
    range:           f32         // Authored range, zero for none.
    direction:       Vector3     // Unit direction the light travels, along the node's -Z axis.
    kind:            LightKind
    radiance:        Vector3     // Color times intensity: lux, candela or nits, by kind.
    spotScale:       f32         // Scale of the cosine to the axis in the spot falloff, or cosine of the barn doors of a rectangle.
    spotOffset:      f32         // Offset of the scaled cosine in the spot falloff, or length of these barn doors, zero for none.
    axisX:           Vector3     // Unit node X axis: the tube axis, the width of a rectangle.
    extentX:         f32         // Sphere or disk radius, half tube length, half rectangle width, or sine of the sun's angular radius.
    axisY:           Vector3     // Unit node Y axis: the height of a rectangle.
    extentY:         f32         // Tube radius, half rectangle height, disk radius, or cosine of the sun's angular radius.
    twoSided:        bool        // Whether a rectangle or disk emits from both faces.
    squaredRange:    bool        // Whether the fade toward the range is squared.
    live:            bool        // Whether the slot holds a light.
    fromPanorama:    bool        // A separate source, never the replacement of an authored sun.
    atmosphereSlot:  u8          // Directional source slot in the scene's atmosphere, or zero.
    scatteringScale: f32 = 1
    indirectScale:   f32 = 1
    bakedShadowKey:  u32
}

internal impl RenderLight
{
    // Thinnest tube light, in meters.
    const MinTubeRadius: f32 = 0.001

    // Returns the record of `light`, not yet placed.
    func from(light: Light)->RenderLight
    {
        var result: #returntype
        result.kind            = light.kind
        result.range           = Math.max(light.range, 0)
        result.radiance        = light.color * Math.max(light.intensity, 0)
        result.scatteringScale = Math.max(light.scatteringScale, 0)
        result.indirectScale   = Math.max(light.indirectScale, 0)
        result.bakedShadowKey  = light.bakedShadowKey <= 0xFF_FFFF ? light.bakedShadowKey : 0
        result.twoSided        = light.twoSided
        result.squaredRange    = light.squaredRange
        result.live            = true
        result.atmosphereSlot  = light.kind == .Directional ? light.atmosphereSlot : 0

        // KHR_lights_punctual: the falloff is the square of the cosine to the axis mapped from
        // [cos outer, cos inner] to [0, 1]. A degenerate cone keeps a narrow transition.
        let cosOuter = Math.cos(light.outerConeAngle.radians)
        let cosInner = Math.cos(Math.min(light.innerConeAngle.radians, light.outerConeAngle.radians))
        result.spotScale  = 1 / Math.max(cosInner - cosOuter, 0.001)
        result.spotOffset = -cosOuter * result.spotScale

        let radius = Math.max(light.radius, 0)
        switch light.kind
        {
        case .Directional:
            let half = Math.clamp(light.angularDiameter.radians * 0.5, 0, Math.ConstF32.Pi / 4)
            result.extentX = Math.sin(half)
            result.extentY = Math.cos(half)

        case .Point, .Spot:
            result.extentX = radius

        case .Tube:

            // A tube is at least a millimeter thick, so that it has a surface to emit from.
            result.extentX = Math.max(light.length, 0) * 0.5
            result.extentY = Math.max(radius, MinTubeRadius)

        case .Rect:
            result.extentX = Math.max(light.width, 0) * 0.5
            result.extentY = Math.max(light.height, 0) * 0.5

            // Flaps opened flat hide nothing.
            let cosine = Math.cos(light.barnDoorAngle.radians)
            result.spotScale  = cosine
            result.spotOffset = cosine > 0.035 ? Math.max(light.barnDoorLength, 0) : 0

        case .Disk:
            result.extentX = radius
            result.extentY = radius
        }

        // A light without a surface emits nothing.
        if light.kind == .Rect and (result.extentX == 0 or result.extentY == 0) or light.kind == .Disk and radius == 0
        {
            result.radiance = {}
        }

        return result
    }

    // Places the light with the node transform `transform`, for row vectors.
    //
    // As KHR_lights_punctual says, the node's scale moves the light but changes neither its range,
    // its size nor its intensity.
    mtd place(transform: Matrix4x4)
    {
        .position  = transform.transformPoint({0, 0, 0})
        .direction = transform.transformDirection({0, 0, -1}).normalizedOrZero()
        if .direction.isZero()
        {
            .direction = {0, 0, -1}
        }

        // An orthonormal frame around the direction, the node's X axis made orthogonal to it.
        let x = transform.transformDirection({1, 0, 0})
        .axisX = (x - .direction * x.dot(.direction)).normalizedOrZero()
        if .axisX.isZero()
        {
            .axisX = Math.abs(.direction.x) < 0.9 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
            .axisX = (.axisX - .direction * .axisX.dot(.direction)).normalized()
        }

        .axisY = (-.direction).cross(.axisX)
    }

    // Returns the luminous intensity, in candela, of the brightest direction of the light: its
    // intensity for a point, spot or tube light, and luminance times area for a rect or disk
    // light, seen across its face.
    mtd const peakIntensity()->f32
    {
        let peak = Math.max(.radiance.x, Math.max(.radiance.y, .radiance.z))
        switch .kind
        {
        case .Rect: return peak * 4 * .extentX * .extentY
        case .Disk: return peak * Math.ConstF32.Pi * .extentX * .extentX
        default:    return peak
        }
    }

    // Returns the distance from the center of the light to its farthest surface point: the
    // half diagonal of a rectangle, the radius of a sphere or disk, half a tube plus its radius.
    mtd const extent()->f32
    {
        switch .kind
        {
        case .Directional: return 0
        case .Tube:        return .extentX + .extentY
        case .Rect:        return Math.sqrt(.extentX * .extentX + .extentY * .extentY)
        default:           return .extentX
        }
    }

    // Returns the full authored range, or the distance beyond which an unbounded local light
    // adds less than `cutoff` to the illuminance. A directional light reaches everywhere.
    mtd const reach(cutoff: f32)->f32
    {
        if .kind == .Directional
        {
            return Swag.F32.Max
        }

        var peak = .peakIntensity()
        if peak <= 0
        {
            return 0
        }
        if .range > 0
        {
            return .range
        }

        var extent = .extent()
        if .kind == .Tube
        {
            // The facing rectangle can present up to 4 / Pi times the tube's nominal candela.
            let halfLength = .extentX + 0.25 * Math.ConstF32.Pi * .extentY
            extent = Math.sqrt(halfLength * halfLength + .extentY * .extentY)
            peak *= 4 / Math.ConstF32.Pi
        }

        // Every point of the emitter is at least this far from the receiver.
        return extent + Math.sqrt(peak / Math.max(cutoff, 1e-30))
    }

    // Reports whether the light lights only the side of a plane: a one-sided rect or disk, which
    // faces along its direction.
    mtd const isOneSided()->bool => (.kind == .Rect or .kind == .Disk) and not .twoSided

    // Returns the radius in meters of the disk that stands for the light's surface in a soft
    // shadow: the sphere, the disk, a disk of the rectangle's area, the mean of a tube's
    // half-length and radius. A directional light returns the tangent of its angular radius,
    // the penumbra it casts per meter between caster and receiver.
    mtd const shadowRadius()->f32
    {
        switch .kind
        {
        case .Directional: return .extentY > 0 ? .extentX / .extentY : 0
        case .Tube:        return (.extentX + .extentY) * 0.5
        case .Rect:        return Math.sqrt(4 * .extentX * .extentY / Math.ConstF32.Pi)
        default:           return .extentX
        }
    }
}

// The lights of a [[Prism.RenderWorld]], one slot per light, with stable handles.
internal struct WorldLights
{
    records:     Array!{RenderLight}
    generations: Array!{u32}
    freeSlots:   Array!{u32}
    liveCount:   u64
    nodeLights:  Array!{LightHandle}     // Light each node of the extracted scene places.
    changes:     Array!{u64}             // Slot and low serial bits of each edit in a bounded ring.
    changeStart: u64                     // First possible serial in the current ring.
    changeEnd:   u64                     // Serial after the last edit.
}

internal impl WorldLights
{
    mtd add(light: Light, transform: Matrix4x4)->LightHandle
        where ends .generations
        where ends .records
        where ends .changes
    {
        var slot: u32
        if .freeSlots.isEmpty()
        {
            slot = cast(u32, .records.count)
            .records.add({})
            .generations.add(0)
            .reserveChanges()
        }
        else
        {
            slot = .freeSlots.popBack()
        }

        .records[slot] = RenderLight.from(light)
        .records[slot].place(transform)
        .generations[slot] += 1
        .liveCount         += 1
        return {slot, .generations[slot]}
    }

    mtd const contains(light: LightHandle)->bool
    {
        return light.isValid() and
               light.slot < .generations.count and
               .generations[light.slot] == light.generation and
               .records[light.slot].live
    }

    mtd remove(light: LightHandle)
        where ends .freeSlots
    {
        .records[light.slot].live = false
        .freeSlots.add(light.slot)
        .liveCount -= 1
    }

    // Retains one edit per light, past which the light table costs no more to read.
    // Readers before a ring growth recover from the light table.
    mtd reserveChanges()
        where ends .changes
    {
        let needed = .records.count
        if needed <= .changes.count
        {
            return
        }

        var size = Math.max(.changes.count, 64)
        while size < needed
        {
            size *= 2
        }

        .changes.resize(size)
        .changeStart = .changeEnd
    }

    // Writers on disjoint lights claim independent entries. Readers publish after all writers finish.
    mtd logChange(slot: u32)
    {
        let serial = Swag.atomicAdd(ref .changeEnd, 1)
        // A writer may resume after the ring wraps. Publish the serial and slot together
        // so the reader detects any overwritten entry and recovers from the table.
        Swag.atomicStore(ref .changes[serial & (.changes.count - 1)], serial << 32 | slot)
    }

    // Appends the slots since `first`, including repeated edits. Returns false if they were overwritten.
    mtd const changesSince(first: u64, slots: *Array!{u32})->bool
        where ends slots
    {
        if first < .changeStart or first > .changeEnd or .changeEnd - first > .changes.count
        {
            return false
        }

        let before = slots.count
        for serial in first until .changeEnd
        {
            let entry = .changes[serial & (.changes.count - 1)]
            if entry >> 32 != (serial & Swag.U32.Max)
            {
                slots.resize(before)
                return false
            }

            slots.add(cast(u32, entry & Swag.U32.Max))
        }

        return true
    }

    // Continues or resets a mirror's journal using the range carried by the hand-off.
    mtd continueChanges(first: u64, entries: [..] const u32)
        where ends .changes
    {
        .reserveChanges()
        if first != .changeEnd or not entries.count
        {
            .changeStart = first
        }

        let skip = entries.count - Math.min(entries.count, .changes.count)
        for index in skip until entries.count
        {
            let serial = first + index
            .changes[serial & (.changes.count - 1)] = serial << 32 | entries[index]
        }

        .changeEnd = first + entries.count
    }

    mtd clear()
    {
        .records.clear()
        .generations.clear()
        .freeSlots.clear()
        .liveCount = 0
        .nodeLights.clear()
        .changeStart = 0
        .changeEnd   = 0
    }
}

impl RenderWorld
{
    // Adds `light`, placed by the node transform `transform`, and returns its handle.
    //
    // The light shines from the origin of the transform along its -Z axis, as the node of a
    // [[Prism.Scene]] places a [[Prism.Light]].
    mtd addLight(light: Light, transform: Matrix4x4)->LightHandle
        where ends .lights.generations
        where ends .lights.records
        where ends .lights.changes
    {
        .ensureLifetime()
        let handle = .lights.add(light, transform)
        .noteLightingChange(handle.slot)
        return handle
    }

    // Moves the live light `light` to the node transform `transform`.
    mtd setLightTransform(light: LightHandle, transform: Matrix4x4)
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        .lights.records[light.slot].place(transform)
        .noteLightingChange(light.slot)
    }

    // Replaces the kind, color, intensity, shape and range of the live light `light` with those
    // of `value`, where it stands.
    mtd setLight(light: LightHandle, value: Light)
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        let record = ref .lights.records[light.slot]
        var placed = RenderLight.from(value)
        placed.position  = record.position
        placed.direction = record.direction
        placed.axisX     = record.axisX
        placed.axisY     = record.axisY
        deref record     = placed
        .noteLightingChange(light.slot)
    }

    // Removes the light `light`; its handle no longer names anything.
    mtd removeLight(light: LightHandle)
        where ends .lights.freeSlots
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        .lights.remove(light)
        .noteLightingChange(light.slot)
    }

    // Reports whether `light` names a live light of this world.
    mtd const containsLight(light: LightHandle)->bool => .lights.contains(light)

    // Returns the number of live lights.
    mtd const lightCount()->u64 => .lights.liveCount

    // Returns the light that node `node` of the extracted scene places, or an invalid handle.
    mtd const lightOf(node: u32)->LightHandle => node < .lights.nodeLights.count ? .lights.nodeLights[node] : {}

    // Returns the world position of the live light `light`.
    mtd const lightPosition(light: LightHandle)->Vector3
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        return .lights.records[light.slot].position
    }

    // Returns the unit world direction of the X axis of the live light `light`: the axis of a
    // tube, the width of a rectangle.
    mtd const lightAxis(light: LightHandle)->Vector3
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        return .lights.records[light.slot].axisX
    }

    // Returns the unit world direction in which the live light `light` shines.
    mtd const lightDirection(light: LightHandle)->Vector3
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        return .lights.records[light.slot].direction
    }
}

internal impl RenderWorld
{
    // Places, moves or removes the light of node `index` of `scene`, now at `world`, shown or
    // hidden by `shown`.
    mtd placeNodeLight(scene: *const Scene, index: u32, world: Matrix4x4, shown: bool)
        where ends .lights.freeSlots
        where ends .lights.generations
        where ends .lights.records
    {
        let node   = ref scene.nodes[index]
        let handle = .lights.nodeLights[index]
        let placed = .lights.contains(handle)
        if not shown or node.light >= scene.lights.count
        {
            if placed
            {
                .removeLight(handle)
                .lights.nodeLights[index] = {}
            }

            return
        }

        if placed
        {
            .placeItem(NodeItem.of(handle), Matrix4x4.createIdentity(), world)
        }
        else
        {
            .lights.nodeLights[index] = .addLight(scene.lights[node.light], world)
        }
    }
}
