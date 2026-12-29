#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A visible camera placed by a node in a [[Prism.Scene]].
struct SceneCameraView
{
    public
    {
        name:  String          // The name of the node or camera, which can be empty.
        node:  u32             // Index in [[Prism.Scene.nodes]].
        rest:  OrbitCamera     // The camera framed from the rest pose, with world +Y as up.
        clips: Array!{u32}     // Indices in [[Prism.Scene.animations]] that move the camera or an ancestor, or change its optics.
    }

    poseNode:   u32
    poseCamera: u32
}

// Cameras that can be used after their source [[Prism.Scene]] has been handed off.
//
// Only the cameras, their ancestor nodes, and the tracks of their transforms and optics are kept. Camera poses
// can be sampled on the host's thread without evaluating the meshes or accessing the renderer.
struct SceneCameras
{
    public items: Array!{SceneCameraView}     // Visible cameras in scene node order.

    rig: AnimationRig
}

private impl SceneCameraView
{
    // Lists clip `clip` once; clips come in order.
    mtd addClip(clip: u32)
    {
        if .clips.isEmpty() or .clips[.clips.count - 1] != clip
        {
            .clips.add(clip)
        }
    }
}

impl SceneCameras
{
    // Creates a pose for these cameras. Keep the camera set at its current address until the pose is released.
    // Set the pose's players and call [[Prism.AnimationInstance.evaluateNodes]] to pose the cameras at their times.
    mtd const createPose()->AnimationInstance => AnimationInstance.create(ref .rig)

    // Returns camera `index` from `pose`, with its field of view or magnification there, or its
    // rest framing if an animated transform collapses it.
    // `index` is in [[Prism.SceneCameras.items]] and `pose` must come from [[Prism.SceneCameras.createPose]].
    mtd const frame(index: u32, pose: *const AnimationInstance)->OrbitCamera
    {
        let entry  = ref .items[index]
        let world  = pose.nodeWorld(entry.poseNode)
        let camera = pose.camera(entry.poseCamera)
        var result = entry.rest
        discard result.lookThrough(ref world, ref camera)
        return result
    }

    internal func of(scene: *const Scene, bounds: Bounds)->SceneCameras
    {
        var result: SceneCameras
        if scene.cameras.isEmpty()
        {
            return result
        }

        let reached = scene.reachedNodes()
        let worlds  = scene.worldTransforms()
        var parents, slots: Array!{u32}
        var included:       Array!{bool}
        parents.resize(scene.nodes.count)
        slots.resize(scene.nodes.count)
        included.resize(scene.nodes.count)
        for ref parent in parents
        {
            deref parent = Swag.U32.Max
        }

        for node, index in scene.nodes
        {
            for child in node.children
            {
                parents[child] = cast(u32, index)
            }
        }

        for node, index in scene.nodes where reached[index] and node.camera < scene.cameras.count
        {
            let camera = ref scene.cameras[node.camera]
            var orbit: OrbitCamera
            orbit.fit(bounds)
            let focus = orbit.target
            if not orbit.lookThrough(ref worlds[index], camera, ref focus)
            {
                continue
            }

            result.items.add({name: node.name.isEmpty() ? camera.name : node.name, node: cast(u32, index), rest: orbit})
            var ancestor = cast(u32, index)
            while ancestor != Swag.U32.Max and not included[ancestor]
            {
                included[ancestor] = true
                ancestor = parents[ancestor]
            }
        }

        if result.items.isEmpty()
        {
            return result
        }

        var poseScene: Scene
        for ref camera in result.items
        {
            camera.poseCamera = cast(u32, poseScene.cameras.count)
            poseScene.cameras.add(scene.cameras[scene.nodes[camera.node].camera])
        }

        for node, index in scene.nodes where included[index]
        {
            slots[index] = cast(u32, poseScene.nodes.count)
            poseScene.nodes.add({translation: node.translation, rotation: node.rotation, scale: node.scale,
                                 matrix: node.matrix, hasMatrix: node.hasMatrix})
        }

        for index in scene.nodes.count where included[index]
        {
            let parent = parents[index]
            if parent == Swag.U32.Max
            {
                poseScene.roots.add(slots[index])
            }
            else
            {
                poseScene.nodes[slots[parent]].children.add(slots[index])
            }
        }

        for clip, index in scene.animations
        {
            var tracks: Animation
            for channel in clip.channels where channel.path.isTransform() and included[channel.target]
            {
                let sampler = cast(u32, tracks.samplers.count)
                tracks.channels.add({slots[channel.target], channel.path, sampler})
                tracks.samplers.add(clip.samplers[channel.sampler])
            }

            for ref camera in result.items
            {
                let source = scene.nodes[camera.node].camera
                for channel in clip.channels where channel.path.target() == .Camera and channel.target == source
                {
                    let sampler = cast(u32, tracks.samplers.count)
                    tracks.channels.add({camera.poseCamera, channel.path, sampler})
                    tracks.samplers.add(clip.samplers[channel.sampler])
                    camera.addClip(cast(u32, index))
                }

                var ancestor = camera.node
                while ancestor != Swag.U32.Max
                {
                    if hasTransformTrack(ref tracks, slots[ancestor])
                    {
                        camera.addClip(cast(u32, index))
                        break
                    }

                    ancestor = parents[ancestor]
                }
            }

            poseScene.animations.add(#move tracks)
        }

        for ref camera in result.items
        {
            camera.poseNode = slots[camera.node]
        }

        result.rig = AnimationRig.create(ref poseScene)
        return result
    }

    private func hasTransformTrack(clip: *const Animation, node: u32)->bool
    {
        for channel in clip.channels where channel.moves(node)
        {
            return true
        }

        return false
    }
}
