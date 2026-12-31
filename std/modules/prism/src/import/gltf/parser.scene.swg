#global namespace Gltf

using Core, Core.Math, Swag

impl Parser
{
    mtd const importLights()->Array!{Light} fail
    {
        var result: #returntype
        for entry, index in .document.extensions.KHR_lights_punctual.lights
        {
            let user = Format.toString("light %", index)
            with var light: Light
            {
                .name           = entry.name
                .color          = try vector3(entry.color, {1, 1, 1}, user, "color")
                .intensity      = entry.intensity
                .range          = entry.range
                .innerConeAngle = Angle.fromRadians(entry.spot.innerConeAngle)
                .outerConeAngle = Angle.fromRadians(entry.spot.outerConeAngle)
            }

            switch entry.kind.toString()
            {
            case "directional": light.kind = .Directional
            case "point":       light.kind = .Point
            case "spot":        light.kind = .Spot
            default:            fail invalidError("glTF light % has the unknown type \"%\"", index, entry.kind)
            }

            if entry.range < 0 or entry.intensity < 0
            {
                fail invalidError("glTF light % has a negative range or intensity", index)
            }

            result.add(#move light)
        }

        return result
    }

    mtd const importCameras()->Array!{Camera} fail
    {
        var result: #returntype
        for entry, index in .document.cameras
        {
            var camera: Camera
            camera.name = entry.name
            let meter = ref entry.extensions.PRISM_lighting
            if not Math.isFinite(meter.compensation) or Math.abs(meter.compensation) > 32
            {
                fail invalidError("glTF camera % needs exposure compensation within 32 stops", index)
            }

            camera.metering.compensation = meter.compensation
            if not meter.exposureLimits.isEmpty()
            {
                let limits = meter.exposureLimits
                if limits.count != 2 or
                   not Math.isFinite(limits[0] + limits[1]) or
                   limits[0] > limits[1] or
                   limits[0] < -32 or
                   limits[1] > 32
                {
                    fail invalidError("glTF camera % needs two ordered exposure limits within 32 stops of EV zero", index)
                }

                camera.metering.overrideRange = true
                camera.metering.minEv100      = limits[0]
                camera.metering.maxEv100      = limits[1]
            }

            switch entry.kind.toString()
            {
            case "perspective":
                let perspective = ref entry.perspective
                if perspective.yfov <= 0 or
                   perspective.yfov >= Math.ConstF32.Pi or
                   perspective.znear <= 0 or
                   (perspective.zfar != 0 and perspective.zfar <= perspective.znear) or
                   perspective.aspectRatio < 0
                {
                    fail invalidError("glTF camera % has an invalid perspective projection", index)
                }

                camera.verticalFov = Angle.fromRadians(perspective.yfov)
                camera.aspect      = perspective.aspectRatio
                camera.nearPlane   = perspective.znear
                camera.farPlane    = perspective.zfar

            case "orthographic":
                let orthographic = ref entry.orthographic
                if orthographic.xmag == 0 or
                   orthographic.ymag == 0 or
                   orthographic.znear < 0 or
                   orthographic.zfar <= orthographic.znear
                {
                    fail invalidError("glTF camera % has an invalid orthographic projection", index)
                }

                camera.kind      = .Orthographic
                camera.xMagnify  = orthographic.xmag
                camera.yMagnify  = orthographic.ymag
                camera.nearPlane = orthographic.znear
                camera.farPlane  = orthographic.zfar

            default:
                fail invalidError("glTF camera % has the unknown type \"%\"", index, entry.kind)
            }

            result.add(#move camera)
        }

        return result
    }

    // Validates the node graph and copies the nodes the selected scene reaches into `scene`.
    mtd importNodes(scene: *Scene) fail
    {
        let nodes = ref .document.nodes
        if nodes.count > .options.maxNodes
        {
            fail limitError("glTF document exceeds the limit of % nodes", .options.maxNodes)
        }

        // Every node has at most one parent.
        var parents: Array!{u32}
        parents.resize(nodes.count)
        for ref parent in parents
        {
            deref parent = Missing
        }

        for node, index in deref nodes
        {
            if node.mesh != Missing and node.mesh >= .document.meshes.count
            {
                fail invalidError("glTF node % refers to missing mesh %", index, node.mesh)
            }

            if node.camera != Missing and node.camera >= scene.cameras.count
            {
                fail invalidError("glTF node % refers to missing camera %", index, node.camera)
            }

            let light = node.extensions.KHR_lights_punctual.light
            if light != Missing and light >= scene.lights.count
            {
                fail invalidError("glTF node % refers to missing light %", index, light)
            }

            try .checkNodeDeformation(scene, cast(u32, index))

            for child in node.children
            {
                if child >= nodes.count
                {
                    fail invalidError("glTF node % refers to missing child node %", index, child)
                }

                if parents[child] != Missing
                {
                    fail invalidError("glTF node % has two parents, nodes % and %", child, parents[child], index)
                }

                parents[child] = cast(u32, index)
            }
        }

        // With one parent per node, a node that no parentless node reaches lies on a cycle.
        var reached: Array!{bool}
        reached.resize(nodes.count)
        var pending: Array!{u32}
        for parent, index in parents where parent == Missing
        {
            pending.add(cast(u32, index))
        }

        while not pending.isEmpty()
        {
            let index = pending.popBack()
            reached[index] = true
            for child in nodes[index].children
            {
                pending.add(child)
            }
        }

        for isReached, index in reached where not isReached
        {
            fail invalidError("glTF node % is part of a cycle in the node hierarchy", index)
        }

        // Every scene lists distinct root nodes.
        var listed: Array!{bool}
        for entry, sceneIndex in .document.scenes
        {
            listed.clear()
            listed.resize(nodes.count)
            for root in entry.nodes
            {
                if root >= nodes.count
                {
                    fail invalidError("glTF scene % refers to missing node %", sceneIndex, root)
                }

                if parents[root] != Missing
                {
                    fail invalidError("glTF scene % lists node %, which has a parent", sceneIndex, root)
                }

                if listed[root]
                {
                    fail invalidError("glTF scene % lists node % twice", sceneIndex, root)
                }

                listed[root] = true
            }
        }

        // Select the default scene, else the first one, else every parentless node.
        var roots: Array!{u32}
        if .document.scene != Missing
        {
            if .document.scene >= .document.scenes.count
            {
                fail invalidError("glTF default scene % does not exist", .document.scene)
            }

            roots = .document.scenes[.document.scene].nodes
        }
        else if not .document.scenes.isEmpty()
        {
            roots = .document.scenes[0].nodes
        }
        else
        {
            for parent, index in parents where parent == Missing
            {
                roots.add(cast(u32, index))
            }
        }

        // Number the reached nodes in depth-first order, then copy them with renumbered children.
        var order:    Array!{u32}
        var renumber: Array!{u32}
        renumber.resize(nodes.count)
        for ref number in renumber
        {
            deref number = Missing
        }

        for index in reversed(roots.count)
        {
            pending.add(roots[index])
        }

        while not pending.isEmpty()
        {
            let index = pending.popBack()
            renumber[index] = cast(u32, order.count)
            order.add(index)
            let children = ref nodes[index].children
            for position in reversed(children.count)
            {
                pending.add(children[position])
            }
        }

        scene.nodes.reserve(order.count)
        for index in order
        {
            var node = try .importNode(index)
            for ref child in node.children
            {
                deref child = renumber[deref child]
            }

            scene.nodes.add(#move node)
        }

        for root in roots
        {
            scene.roots.add(renumber[root])
        }

        .sceneNodes = #move renumber
    }

    mtd importNode(index: u32)->Node fail
    {
        let node = ref .document.nodes[index]
        with var result: #returntype
        {
            .sourceIndex = index
            .name        = node.name
            .mesh        = node.mesh
            .camera      = node.camera
            .skin        = node.skin
            .weights     = node.mesh != Missing and me.markTargets[node.mesh] ? {} : node.weights
            .light       = node.extensions.KHR_lights_punctual.light
            .visible     = node.extensions.KHR_node_visibility.visible
            .children    = node.children
        }

        // glTF stores a matrix in column-major order for column vectors. Read in order into
        // rows, it is the same transform for row vectors.
        switch node.matrix.count
        {
        case 0:
            break

        case 16:
            for value, element in node.matrix
            {
                result.matrix.m[element / 4, element % 4] = value
            }

            result.hasMatrix = true

        default:
            fail invalidError("glTF node % matrix needs 16 numbers", index)
        }

        let user = Format.toString("node %", index)
        result.translation = try vector3(node.translation, {0, 0, 0}, user, "translation")
        result.scale       = try vector3(node.scale, {1, 1, 1}, user, "scale")
        let rotation = try vector4(node.rotation, {0, 0, 0, 1}, user, "rotation")
        result.rotation = {rotation.x, rotation.y, rotation.z, rotation.w}

        result.instances = try .importInstances(index, user)
        return result
    }

    // Reads the `EXT_mesh_gpu_instancing` placements of node `index`.
    mtd importInstances(index: u32, user: string)->Array!{Transform3} fail
    {
        var result: #returntype
        let attributes = ref .document.nodes[index].extensions.EXT_mesh_gpu_instancing.attributes
        if attributes.translation == Missing and
           attributes.rotation == Missing and
           attributes.scale == Missing
        {
            return result
        }

        if .document.nodes[index].mesh == Missing
        {
            fail invalidError("glTF % has instances but no mesh", user)
        }

        // Instance attributes are float, or integers under KHR_mesh_quantization.
        let quantizedIntegers = .quantized ? Encoding.Normalized | Encoding.Integer : Encoding.None
        let rotationEncodings = Encoding.Float | Encoding.Snorm8 | Encoding.Snorm16
        var count = Swag.U64.Max

        // Checked against the limit of the import before the elements are built.
        func read(parser: *Parser, accessor: u32, name: string, components: u32, allowed: Encoding, count: *u64, user: string)->AccessorData fail
        {
            if accessor == Missing
            {
                return AccessorData{bytes: ""}
            }

            let shape = try parser.accessorShape(accessor, user)
            if not shape.isShaped(components, allowed)
            {
                fail invalidError("glTF accessor % holds instance % values of an invalid type", accessor, name)
            }

            if deref count != Swag.U64.Max and shape.count != deref count
            {
                fail invalidError("glTF % has instance attributes of different counts", user)
            }

            let limit = parser.options.maxInstances
            if shape.count > limit or parser.instanceCount > limit - shape.count
            {
                fail limitError("glTF scene exceeds the limit of % instances", limit)
            }

            deref count = shape.count
            return try parser.accessor(accessor, user)
        }

        let translations = try read(me, attributes.translation, "TRANSLATION", 3, .Float | quantizedIntegers, ref count, user)
        let rotations    = try read(me, attributes.rotation, "ROTATION", 4, rotationEncodings, ref count, user)
        let scales       = try read(me, attributes.scale, "SCALE", 3, .Float | quantizedIntegers, ref count, user)

        .instanceCount += count

        result.reserve(count)
        for instance in count
        {
            var placement = Transform3.Identity
            if attributes.translation != Missing
            {
                placement.position = translations.vector3(instance)
            }

            if attributes.scale != Missing
            {
                placement.scale = scales.vector3(instance)
            }

            if attributes.rotation != Missing
            {
                let rotation = rotations.vector4(instance)
                placement.rotation = {rotation.x, rotation.y, rotation.z, rotation.w}
            }

            result.add(placement)
        }

        return result
    }
}
