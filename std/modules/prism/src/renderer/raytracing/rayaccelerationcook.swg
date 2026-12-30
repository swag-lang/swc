#global internal

using Core

// A local snapshot of a small, resident scene's native BLAS and initial TLAS.
struct RayAccelerationCook
{
    key:      Cook.Key
    path:     String
    bytes:    Array!{u8}
    save:     bool
    restored: bool
    pending:  maybe *Gpu.VulkanAccelerationRestore
}

impl RayAccelerationCook
{
    const Cooker   = Cook.Cooker{name: "prism-ray-acceleration", version: 1}
    const Resource = "structures"

    // Both geometry and primitive order matter: hit indices name Prism's triangle records.
    func geometryKey(device: *const VulkanDevice, source: *const Scene, scene: *const RayScene, fastBuild: bool)->Cook.Key
    {
        var key = Cook.KeyBuilder.create(Cooker)
        key.add("device", cast([..] const u8, device.features().identity))
        key.addNumber("fastBuild", cast(u64, fastBuild))
        key.add("vertices", sourceBytes(scene.vertices.toSlice()))
        key.add("triangles", sourceBytes(scene.triangles.toSlice()))
        key.add("primitives", sourceBytes(scene.primitives.toSlice()))
        for material in scene.materials
        {
            key.addNumber("coverage", cast(u64, material.flags & RayScene.RayCandidateFlags))
        }

        for index in scene.primitives.count where scene.variantCandidates.contains(cast(u32, index))
        {
            key.addNumber("variant", index)
        }

        let transforms = source.worldTransforms()
        key.add("transforms", sourceBytes(transforms.toSlice()))
        for ref node in source.nodes
        {
            key.addNumber("mesh", cast(u64, node.mesh))
            key.addNumber("visible", cast(u64, node.visible))
            key.add("instances", sourceBytes(node.instances.toSlice()))
        }

        return key.finish()
    }

    private func sourceBytes!{T}(values: [..] const T)->[..] const u8
        => Swag.makeSlice(cast([*] const u8, values.buffer), values.count * #sizeof(T))

    // The TLAS's custom instance indices follow the traced world, including culled placeholders.
    func placementKey(scene: *const RayScene)->u64
    {
        var hash = 0_u64
        for instance in scene.ordered
        {
            hash = Hash.xxHash64(sourceBytes(instance.toWorld), hash)
            hash = Hash.xxHash64(sourceBytes([instance.primitive, cast(u32, instance.deforming())]), hash)
        }

        return hash
    }
}

impl RayTracingScene
{
    // A snapshot is local to this driver. A miss can be filled after a successful hardware frame.
    mtd readAccelerationCook(cache: *Cook.Cache, device: *VulkanDevice, source: *const Scene, scene: *const RayScene, onDemand: bool)
    {
        .cook.key  = RayAccelerationCook.geometryKey(device, source, scene, .preferFastBuild)
        .cook.path = cache.localPath(RayAccelerationCook.Cooker, .cook.key)
        if .cook.path.isEmpty()
        {
            return
        }

        .cook.save  = onDemand
        .cook.bytes = readCookedResource(.cook.path.toString(),
                                         RayAccelerationCook.Cooker,
                                         .cook.key,
                                         .Acceleration,
                                         RayAccelerationCook.Resource)
    }

    private mtd accelerationCookHandles()->Array!{AccelerationStructureHandle}
    {
        var handles: #returntype
        for bottom in .bottoms where bottom.isValid()
        {
            handles.add(bottom)
        }

        handles.add(.top)
        return handles
    }

    // Restores all static structures for the exact initial placement order. Falls back as a unit.
    mtd startAccelerationCookRestore(device: *VulkanDevice, scene: *const RayScene, activity: maybe *ViewActivityLog)->bool fail
    {
        let packet = #move .cook.bytes
        if not .top.isValid() or .placements.isEmpty()
        {
            return false
        }

        let handles = .accelerationCookHandles()
        let bytes   = packet.toSlice()
        if bytes.count < 16 or
           Gpu.accelerationWord(bytes, 0) != RayAccelerationCook.placementKey(scene) or
           Gpu.accelerationWord(bytes, 8) != handles.count
        {
            return false
        }

        var blobs: Array!{#type [..] const u8}
        var offset = 16_u64
        for _ in handles.count
        {
            if bytes.count - offset < 8
            {
                return false
            }

            let size = Gpu.accelerationWord(bytes, offset)
            offset += 8
            if size > bytes.count - offset
            {
                return false
            }

            blobs.add(bytes[offset until offset + size])
            offset += size
        }

        if offset != bytes.count
        {
            return false
        }

        .cook.pending = try device.beginAccelerationRestore(handles.toSlice(), blobs.toSlice(), viewPipelineObserver(activity))
        return true
    }

    mtd finishAccelerationCookRestore(device: *VulkanDevice, scene: *const RayScene)->bool fail
    {
        let restore = unwrap .cook.pending
        .cook.pending = null
        defer device.releaseAccelerationRestore(restore)
        if .instanceRevision != scene.instanceRevision
        {
            return false
        }

        let handles = .accelerationCookHandles()
        try device.finishAccelerationRestore(restore, handles.toSlice())
        .cook.save     = false
        .cook.restored = true
        .submitted()
        return true
    }

    // Publishes only after a frame submitted the BLAS and TLAS that it actually used.
    mtd publishAccelerationCook(device: *VulkanDevice, scene: *const RayScene, cache: *Cook.Cache) fail
    {
        .cook.save = false
        if .placements.isEmpty() or .placements.count > FastBuildTriangleLimit
        {
            return
        }

        let handles = .accelerationCookHandles()
        let blobs   = try device.serializeAcceleration(handles.toSlice())
        var packet: Array!{u8}
        Cook.appendValue(ref packet, RayAccelerationCook.placementKey(scene))
        Cook.appendValue(ref packet, blobs.count)
        for ref blob in blobs
        {
            Cook.appendValue(ref packet, blob.count)
            packet.add(blob.toSlice())
        }

        var pack = Streaming.Pack.Writer.create(RayAccelerationCook.Cooker.producer(), .cook.key.value64())
        let parts: [1] [..] const u8 = [packet.toSlice()]
        pack.add(cast(u32, CookedSection.Acceleration), RayAccelerationCook.Resource, parts)
        let content = pack.finish()
        let name = Cook.Cache.fileName(RayAccelerationCook.Cooker, .cook.key)
        discard cache.putLocal(name, content.toSlice())
    }
}
