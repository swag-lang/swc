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

// One punctual light in world space, as the renderer evaluates it.
//
// Lights are stored as one array of these records, in slot order, so light culling walks them in
// order and the GPU copy is a direct conversion of the array.
internal struct RenderLight
{
    position:   Vector3             // Origin of a point or spot light.
    range:      f32                 // Authored range, zero for none.
    direction:  Vector3             // Unit direction the light travels, along the node's -Z axis.
    kind:       LightKind
    radiance:   Vector3             // Color times intensity: lux for a directional light, candela otherwise.
    spotScale:  f32                 // Scale of the cosine to the axis in the spot falloff.
    spotOffset: f32                 // Offset of the scaled cosine in the spot falloff.
    live:       bool                // Whether the slot holds a light.
}

internal impl RenderLight
{
    // Returns the record of `light`, not yet placed.
    func from(light: Light)->RenderLight
    {
        var result: #returntype
        result.kind     = light.kind
        result.range    = Math.max(light.range, 0)
        result.radiance = light.color * Math.max(light.intensity, 0)
        result.live     = true

        // KHR_lights_punctual: the falloff is the square of the cosine to the axis mapped from
        // [cos outer, cos inner] to [0, 1]. A degenerate cone keeps a narrow transition.
        let cosOuter = Math.cos(light.outerConeAngle.radians)
        let cosInner = Math.cos(Math.min(light.innerConeAngle.radians, light.outerConeAngle.radians))
        result.spotScale  = 1 / Math.max(cosInner - cosOuter, 0.001)
        result.spotOffset = -cosOuter * result.spotScale
        return result
    }

    // Places the light with the node transform `transform`, for row vectors.
    //
    // As KHR_lights_punctual says, the node's scale moves the light but changes neither its range
    // nor its intensity.
    mtd place(transform: Matrix4x4)
    {
        .position  = transform.transformPoint({0, 0, 0})
        .direction = transform.transformDirection({0, 0, -1}).normalizedOrZero()
        if .direction.isZero()
        {
            .direction = {0, 0, -1}
        }
    }

    // Returns the spot falloff toward the unit direction `toPoint` from the light.
    mtd const spotFalloff(toPoint: Vector3)->f32
    {
        let x = Math.clamp(.direction.dot(toPoint) * .spotScale + .spotOffset, 0, 1)
        return x * x
    }

    // Returns the distance beyond which the light adds less than `cutoff` to the illuminance, its
    // range when that is shorter. A directional light reaches everywhere.
    mtd const reach(cutoff: f32)->f32
    {
        if .kind == .Directional
        {
            return Swag.F32.Max
        }

        let peak  = Math.max(.radiance.x, Math.max(.radiance.y, .radiance.z))
        let fades = Math.sqrt(peak / Math.max(cutoff, 1e-30))
        return .range > 0 ? Math.min(.range, fades) : fades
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
}

internal impl WorldLights
{
    mtd add(light: Light, transform: Matrix4x4)->LightHandle
    {
        var slot: u32
        if .freeSlots.isEmpty()
        {
            slot = cast(u32, .records.count)
            .records.add({})
            .generations.add(0)
        }
        else
        {
            slot = .freeSlots.popBack()
        }

        .records[slot] = RenderLight.from(light)
        .records[slot].place(transform)
        .generations[slot] += 1
        .liveCount += 1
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
    {
        .records[light.slot].live = false
        .freeSlots.add(light.slot)
        .liveCount -= 1
    }

    mtd clear()
    {
        .records.clear()
        .generations.clear()
        .freeSlots.clear()
        .liveCount = 0
        .nodeLights.clear()
    }
}

impl RenderWorld
{
    // Adds `light`, placed by the node transform `transform`, and returns its handle.
    //
    // The light shines from the origin of the transform along its -Z axis, as the node of a
    // [[Prism.Scene]] places a [[Prism.Light]].
    mtd addLight(light: Light, transform: Matrix4x4)->LightHandle => .lights.add(light, transform)

    // Moves the live light `light` to the node transform `transform`.
    mtd setLightTransform(light: LightHandle, transform: Matrix4x4)
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        .lights.records[light.slot].place(transform)
    }

    // Removes the light `light`; its handle no longer names anything.
    mtd removeLight(light: LightHandle)
    {
        Swag.assert(.lights.contains(light), "the light was removed")
        .lights.remove(light)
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
    {
        let node   = ref scene.nodes[index]
        let handle = .lights.nodeLights[index]
        let placed = .lights.contains(handle)
        if not shown or node.light >= scene.lights.count
        {
            if placed
            {
                .lights.remove(handle)
                .lights.nodeLights[index] = {}
            }

            return
        }

        if placed
        {
            .lights.records[handle.slot].place(world)
        }
        else
        {
            .lights.nodeLights[index] = .lights.add(scene.lights[node.light], world)
        }
    }
}
