#global internal

using Core, Core.Math, Swag

// An optional hierarchy of authored local light ranges. Its index list also holds the locals with
// no finite bound. Both address the original lamp table, including its directional prefix.
struct TracedLightBounds
{
    data: ElementArray = {concurrentRead: true}
    index: u32
}

impl TracedLightBounds
{
    const MinBoundedLights = 32_u32

    mtd prepare(device: IDevice, lights: [..] const TracedLight, directionals: u32) fail
    {
        .index = 0
        if lights.count < directionals + MinBoundedLights
        {
            .data.release(device)
            return
        }

        let elements = pack(lights, directionals)
        if elements.isEmpty() or elements.count * #sizeof(Vector4) > device.features().maxStorageBufferBytes
        {
            .data.release(device)
            return
        }

        catch .data.write(device, elements.toSlice()) as error
        {
            if not (error is GpuMemoryBudgetError)
            {
                fail error
            }

            .data.release(device)
            return
        }

        .index = .data.descriptor.index
    }

    // One header, two texels per node, then four lamp indices per texel. The unbounded
    // lights come first, then any finite lights outside the hierarchy, then its leaves.
    func pack(lights: [..] const TracedLight, directionals: u32)->Array!{Vector4}
    {
        var boxes: Array!{Bounds}
        var local, unbounded, outside: Array!{u32}
        for index in directionals until lights.count
        {
            let light = ref lights[index]
            if light.range <= 0
            {
                unbounded.add(cast(u32, index))
                continue
            }

            // Round outward even when a small range is next to a large world coordinate.
            let place = light.position
            let magnitude = Math.max(Math.abs(place.x), Math.max(Math.abs(place.y), Math.abs(place.z)))
            let radius = light.range + Math.max(light.range, magnitude) * 2e-7
            let pad = Vector3{radius, radius, radius}
            let box = Bounds{min: place - pad, max: place + pad}
            if box.min.isFinite() and box.max.isFinite()
            {
                boxes.add(box)
                local.add(cast(u32, index))
            }
            else
            {
                outside.add(cast(u32, index))
            }
        }

        var result: #returntype
        let hasTree = boxes.count >= MinBoundedLights
        if not hasTree and unbounded.count < Shading.MinUnboundedLampSet
        {
            return result
        }

        var nodes: Array!{Gpu.BvhNode}
        var order: Array!{u32}
        if hasTree
        {
            discard Gpu.buildBvh(boxes.toSlice(), cast(u32, unbounded.count + outside.count), ref nodes, ref order)
        }
        else
        {
            outside.add(local.toSlice())
        }

        let first = 1 + nodes.count * 2
        let flat  = unbounded.count + outside.count
        let words = flat + order.count
        result.resize(first + (words + 3) / 4)
        result[0] = {cast #bit (f32, cast(u32, first * 4)), cast #bit (f32, cast(u32, unbounded.count)),
                     cast #bit (f32, cast(u32, nodes.count)), cast #bit (f32, cast(u32, flat))}
        if hasTree
        {
            var cursor = 0_u32
            packNode(nodes.toSlice(), 0, result.toSlice(), ref cursor)
        }

        let indices = cast([*] u32, ref result[first])
        for light, index in unbounded
        {
            indices[index] = light
        }

        for light, index in outside
        {
            indices[unbounded.count + index] = light
        }

        for item, index in order
        {
            indices[flat + index] = local[item]
        }

        return result
    }

    // Preorder lets a query walk to the next element or skip a subtree without a shader stack.
    private func packNode(nodes: [..] const Gpu.BvhNode, index: u32, elements: [..] Vector4, cursor: *u32)
    {
        let node = nodes[index]
        let at   = 1 + deref cursor * 2
        deref cursor += 1
        var next = node.first
        if node.count == 0
        {
            packNode(nodes, node.first, elements, cursor)
            packNode(nodes, node.first + 1, elements, cursor)
            next = deref cursor
        }

        elements[at]     = {node.lo.x, node.lo.y, node.lo.z, cast #bit (f32, next)}
        elements[at + 1] = {node.hi.x, node.hi.y, node.hi.z, cast #bit (f32, node.count)}
    }
}
