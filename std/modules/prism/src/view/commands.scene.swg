#global public

using Core, Core.Errors

// The views a command can give the camera.
enum CameraPreset
{
    Front         // Looks along -Z, the glTF front view.
    Back          // Looks along +Z.
    Left          // Looks at the left side of the model, along +X.
    Right         // Looks at the right side of the model, along -X.
    Top           // Looks down, as high as the camera goes.
    Bottom        // Looks up, as low as the camera goes.
    Isometric     // Looks from a corner, above the horizon.
}

// What a scene holds, from [[Prism.ViewCommands.SceneStats]].
struct SceneCounts
{
    public
    {
        nodes:             u64              // Nodes of the scene.
        roots:             u64              // Nodes without a parent.
        meshes:            u64              // Meshes placed by nodes.
        primitives:        u64              // Primitives of every mesh.
        triangles:         u64              // Triangles of the geometry held in memory; geometry left in files is not counted.
        points:            u64              // Points drawn beside the triangles.
        lines:             u64              // Line segments drawn beside the triangles.
        materials:         u64              // Surfaces used by primitives.
        textures:          u64              // Images read through samplers.
        images:            u64              // Decoded images.
        lights:            u64              // Lights placed by nodes.
        decals:            u64              // World-space material projections.
        waterSurfaces:     u64              // Placed water surfaces of the scene.
        cameras:           u64              // Authored cameras.
        skins:             u64              // Joint hierarchies.
        animations:        u64              // Clips.
        variants:          u64              // Material variants.
        skippedPrimitives: u64              // Curves and surfaces the importer left out.
        boundsMin:         Math.Vector3     // Smallest corner of the scene, in world units.
        boundsMax:         Math.Vector3     // Largest corner of the scene, in world units.
        meshPlacements:    u64              // Authored mesh placements across all nodes, including instances.
    }
}

// A node of the scene, from [[Prism.ViewCommands.SceneNodes]].
struct SceneNodeInfo
{
    public
    {
        index:    u64        // Index in [[Prism.Scene.nodes]].
        name:     String     // Name given by the source file, possibly empty.
        mesh:     s64        // Index of its mesh, or -1.
        light:    s64        // Index of its light, or -1.
        camera:   s64        // Index of its camera, or -1.
        visible:  bool       // Whether the node and its subtree are shown.
        children: u64        // How many children it has.
    }
}

// The nodes a command listed, from [[Prism.ViewCommands.SceneNodes]].
struct SceneNodeList
{
    public
    {
        total: u64     // Nodes of the scene.
        nodes: Array!{SceneNodeInfo}     // The nodes asked for, by index.
    }
}

// A light of the scene, from [[Prism.ViewCommands.SceneLights]].
struct SceneLightInfo
{
    public
    {
        node:      u64              // Index of the node that places the light in [[Prism.Scene.nodes]].
        light:     Light            // The light, in the units of [[Prism.Light]].
        position:  Math.Vector3     // Position in the world.
        direction: Math.Vector3     // Direction in the world that a directional, spot, rect or disk light faces.
    }
}

// The lights of the scene, from [[Prism.ViewCommands.SceneLights]].
struct SceneLightList
{
    public
    {
        lights: Array!{SceneLightInfo}     // Every placed light, by node.
    }
}

// A clip of the scene, from [[Prism.ViewCommands.AnimationState]].
struct AnimationClipInfo
{
    public
    {
        clip:     u64        // One-based number of the clip, as `clip:` takes it.
        name:     String     // Name given by the source file, possibly empty.
        duration: f32        // Length in seconds.
    }
}

// A player of the view, from [[Prism.ViewCommands.AnimationState]].
struct AnimationPlayerInfo
{
    public
    {
        player:  u64      // One-based number of the player, as `player:` takes it.
        clip:    u64      // One-based number of the clip it plays, or zero for none.
        time:    f32      // Position in the clip, in seconds.
        speed:   f32      // Clip seconds per real second.
        weight:  f32      // Share in the blended pose, zero to one.
        looping: bool     // Whether the clip starts over at its end.
        paused:  bool     // Whether the time stands still.
    }
}

// The clips of the scene and the players that pose it, from [[Prism.ViewCommands.AnimationState]].
struct AnimationReport
{
    public
    {
        clips:   Array!{AnimationClipInfo}       // Every clip of the scene.
        players: Array!{AnimationPlayerInfo}     // Every player of the view.
    }
}

// The material variants of the scene, from [[Prism.ViewCommands.VariantState]].
struct MaterialVariantReport
{
    public
    {
        variant:  u64     // One-based number of the variant shown, or zero for the scene's own materials.
        variants: Array!{String}     // Name of every variant of the scene.
    }
}

// What a host remembers of its scene so that commands can answer without holding it: the counts,
// nodes, clips, variants, bounds and cameras. The host builds it with [[Prism.SceneSummary.of]] before it
// hands the scene to its view.
struct SceneSummary
{
    public
    {
        counts:      SceneCounts                   // What the scene holds.
        nodes:       Array!{SceneNodeInfo}         // Every node, by index.
        lights:      Array!{SceneLightInfo}        // Every light that a node places, where the scene was imported.
        clips:       Array!{AnimationClipInfo}     // Every clip.
        variants:    Array!{String}                // Name of every material variant, by index.
        bounds:      Bounds                        // The bounds of the scene.
        cameras:     SceneCameras                  // Authored cameras with the tracks of their transforms and optics.
        authored:    OrbitCamera                   // The view of the camera the scene opens on, when it has one.
        hasAuthored: bool                          // Whether `authored` is the view of a camera of the scene.
    }
}

impl SceneSummary
{
    // Returns the summary of `scene`.
    func of(scene: *const Scene)->SceneSummary
    {
        var result: #returntype
        result.bounds = scene.bounds()
        result.counts = sceneCounts(scene, result.bounds)
        result.variants.add(scene.variants.toSlice())
        for node, index in scene.nodes
        {
            result.nodes.add({index, node.name, node.mesh == NoMesh ? -1 : cast(s64, node.mesh),
                              node.light == NoLight ? -1 : cast(s64, node.light),
                              node.camera == NoCamera ? -1 : cast(s64, node.camera), node.visible, node.children.count})
        }

        if not scene.lights.isEmpty()
        {
            let worlds = scene.worldTransforms()
            for node, index in scene.nodes where node.light != NoLight
            {
                let world = worlds[index]
                result.lights.add({index, scene.lights[node.light], world.transformPoint({0, 0, 0}),
                                   world.transformDirection({0, 0, -1}).normalized()})
            }
        }

        for clip, index in scene.animations
        {
            result.clips.add({index + 1, clip.name, clip.duration()})
        }

        result.cameras     = SceneCameras.of(scene, result.bounds)
        result.hasAuthored = not result.cameras.items.isEmpty()
        if result.hasAuthored
        {
            result.authored = result.cameras.items[0].rest
            for ref item in result.cameras.items where scene.openingCamera != NoCamera and scene.nodes[item.node].camera == scene.openingCamera
            {
                result.authored = item.rest
                break
            }
        }
        else
        {
            result.authored.fit(result.bounds)
        }

        return result
    }
}

// Arguments of [[Prism.ViewCommands.SetFov]].
struct FovArguments
{
    public
    {
        degrees: f32     // Vertical angle, above 1 and below 170 degrees.
    }
}

// Arguments of [[Prism.ViewCommands.SetProjection]].
struct ProjectionArguments
{
    public
    {
        orthographic: bool     // Whether the view is orthographic instead of in perspective.
    }
}

// Arguments of [[Prism.ViewCommands.SetPreset]].
struct PresetArguments
{
    public
    {
        view: CameraPreset     // Side the camera looks from.
    }
}

// Arguments of [[Prism.ViewCommands.SetVariant]].
struct VariantArguments
{
    public
    {
        variant: u64     // Number of the variant, from 1, or 0 for the materials of the scene.
    }
}

// Arguments of [[Prism.ViewCommands.FitScene]].
struct FitArguments
{
    public
    {
        authored: bool     // Takes the view of the camera the scene opens on.
    }
}

// Arguments of [[Prism.ViewCommands.SceneNodes]].
struct NodeListArguments
{
    public
    {
        offset: u64           // First node to list, from 0.
        count:  u64 = 100     // Number of nodes to list, up to 1000.
    }
}

// Arguments of [[Prism.ViewCommands.SetAnimation]].
struct AnimationArguments
{
    public
    {
        player:  u64 = 1     // Number of the player, from 1.
        clip:    u64         // Number of the clip, from 1, or 0 for none.
        time:    f32         // Time in the clip, in seconds.
        speed:   f32         // Playback speed.
        weight:  f32         // Share in the pose, from 0 to 1.
        looping: bool        // Whether the clip starts again at its end.
        paused:  bool        // Whether the player is paused.
    }
}

impl ViewCommands
{
    // Sets the vertical field of view of the camera and returns a [[Prism.CameraChange]].
    const SetFov = Commands.Spec{
        name: "prism.view.camera.fov.set",
        title: "Set Field of View",
        description: "Change the vertical field of view of the 3D camera, which becomes a perspective one.",
        argumentHelp: "Pass degrees: with a vertical angle above 1 and below 170 degrees.",
        argumentType: FovArguments,
        argumentRequired: true}

    // Chooses a perspective or an orthographic view and returns a [[Prism.CameraChange]].
    const SetProjection = Commands.Spec{
        name: "prism.view.camera.projection.set",
        title: "Set Projection",
        description: "Show the scene in perspective or in an orthographic view of the same height at the target.",
        argumentHelp: "Pass orthographic: true or orthographic: false.",
        argumentType: ProjectionArguments,
        argumentRequired: true}

    // Turns the camera to one of the usual views and returns a [[Prism.CameraChange]].
    const SetPreset = Commands.Spec{
        name: "prism.view.camera.preset",
        title: "Camera View",
        description: "Look at the model from the front, the back, a side, above, below or a corner, keeping the target and the distance.",
        argumentHelp: "Pass view: with Front, Back, Left, Right, Top, Bottom or Isometric.",
        argumentType: PresetArguments,
        argumentRequired: true}

    // Frames the scene with the camera and returns a [[Prism.CameraChange]].
    const FitScene = Commands.Spec{
        name: "prism.view.camera.fit",
        title: "Fit Camera to Scene",
        description: "Move the camera so that the whole scene is in view, keeping its direction.",
        argumentHelp: "Pass authored: true to take the view of the camera the scene opens on instead.",
        argumentType: FitArguments}

    // Reads the [[Prism.SceneCounts]] of the scene.
    const SceneStats = Commands.Spec{
        name: "prism.scene.stats",
        title: "Scene Statistics",
        description: "Count the scene resources, mesh placements and triangles, and read its bounds."}

    // Lists the nodes of the scene as a [[Prism.SceneNodeList]].
    const SceneNodes = Commands.Spec{
        name: "prism.scene.node.list",
        title: "List Scene Nodes",
        description: "List the nodes of the scene by index, with their name, mesh, light, camera and visibility.",
        argumentHelp: "Pass offset: with the first node to list, from 0, and count: with how many, up to 1000. The default is the first 100.",
        argumentType: NodeListArguments}

    // Lists the lights of the scene as a [[Prism.SceneLightList]].
    const SceneLights = Commands.Spec{
        name: "prism.scene.light.list",
        title: "List Scene Lights",
        description: "List the lights of the scene with their shape, intensity, range, size, position and direction, as they were imported."}

    // Reads the clips of the scene and the players of the view as an [[Prism.AnimationReport]].
    const AnimationState = Commands.Spec{
        name: "prism.animation.get",
        title: "Read Animation",
        description: "List the clips of the scene, with their length, and the players that pose it, with the clip, time and speed of each."}

    // Changes a player of the view and returns the [[Prism.AnimationReport]].
    const SetAnimation = Commands.Spec{
        name: "prism.animation.set",
        title: "Set Animation",
        description: "Play, pause or change a clip of the scene: pick the clip a player plays, its time, its speed, its weight, whether it loops.",
        argumentHelp: "Pass player: with its number from 1, or the next number to add one (default 1). Then any of clip: with a clip number from 1, or 0 for none, time: in seconds, speed:, weight: from 0 to 1, looping: true or false, paused: true or false.",
        argumentType: AnimationArguments,
        argumentRequired: true}

    // Reads the material variants of the scene as a [[Prism.MaterialVariantReport]].
    const VariantState = Commands.Spec{
        name: "prism.scene.variant.get",
        title: "Read Material Variants",
        description: "List the material variants of the scene and the one it shows."}

    // Shows a material variant of the scene and returns a [[Prism.CameraChange]].
    const SetVariant = Commands.Spec{
        name: "prism.scene.variant.set",
        title: "Set Material Variant",
        description: "Show the scene with the materials of one of its variants.",
        argumentHelp: "Pass variant: with a variant number from 1, or 0 for the scene's own materials.",
        argumentType: VariantArguments,
        argumentRequired: true}

    // Registers the commands that follow the camera, the scene and the animation of the host, as far
    // as it gave them, on `target`.
    //
    // The camera commands need the camera, the scene commands `summary`, and the animation commands
    // `summary` and `players`, which the host advances itself; each change is offered to
    // `acceptPlayers`, then handed to the view with [[Prism.View.setAnimation]].
    internal mtd const registerScene(catalog: *Commands.Catalog, target, label: string) fail
        where ends catalog
    {
        let cameraDisabled = not .cameraReady
        let cameraReason   = cameraDisabled ? "The view's camera is unavailable" : ""
        var bindings: Array!{Commands.Binding}
        bindings.add(Commands.Binding{spec: SetFov, disabled: cameraDisabled, reason: cameraReason,
                                      invoke: func|provider = me|(_, arguments, receive) fail
                                      {
                                          var input: FovArguments
                                          let parsed = try Commands.parse(ref input, arguments)
                                          if not parsed.isSet(ref input.degrees) or not (input.degrees > 1 and input.degrees < 170)
                                          {
                                              fail BadParameterError{"The field of view needs degrees: above 1 and below 170"}
                                          }

                                          provider.camera.setOrthographic(false)
                                          provider.camera.verticalFov = Math.Angle.fromDegrees(input.degrees)
                                          let change = provider.cameraChanged()
                                          if receive
                                          {
                                              try receive(change)
                                          }
                                      }})
        bindings.add(Commands.Binding{spec: SetProjection, disabled: cameraDisabled, reason: cameraReason,
                                      invoke: func|provider = me|(_, arguments, receive) fail
                                      {
                                          var input: ProjectionArguments
                                          let parsed = try Commands.parse(ref input, arguments)
                                          if not parsed.isSet(ref input.orthographic)
                                          {
                                              fail BadParameterError{"The projection needs orthographic"}
                                          }

                                          provider.camera.setOrthographic(input.orthographic)
                                          let change = provider.cameraChanged()
                                          if receive
                                          {
                                              try receive(change)
                                          }
                                      }})
        bindings.add(Commands.Binding{spec: SetPreset, disabled: cameraDisabled, reason: cameraReason,
                                      invoke: func|provider = me|(_, arguments, receive) fail
                                      {
                                          var input: PresetArguments
                                          let parsed = try Commands.parse(ref input, arguments)
                                          if not parsed.isSet(ref input.view)
                                          {
                                              fail BadParameterError{"The camera view needs view"}
                                          }

                                          var yaw, pitch: f32
                                          switch input.view
                                          {
                                              case .Back:
                                              yaw = 180

                                              case .Left:
                                              yaw = -90

                                              case .Right:
                                              yaw = 90

                                              case .Top:
                                              pitch = OrbitCamera.MaxPitch

                                              case .Bottom:
                                              pitch = -OrbitCamera.MaxPitch

                                              case .Isometric:
                                              yaw   = 45
                                              pitch = 35

                                              default:
                                              break
                                          }

                                          provider.camera.yaw   = Math.Angle.fromDegrees(yaw)
                                          provider.camera.pitch = Math.Angle.fromDegrees(pitch)
                                          let change = provider.cameraChanged()
                                          if receive
                                          {
                                              try receive(change)
                                          }
                                      }})

        if .summary
        {
            bindings.add(Commands.Binding{spec: FitScene, disabled: cameraDisabled, reason: cameraReason,
                                          invoke: func|provider = me|(_, arguments, receive) fail
                                          {
                                              var input: FitArguments
                                              discard try Commands.parse(ref input, arguments)
                                              let summary = unwrap provider.summary
                                              if input.authored
                                              {
                                                  if not summary.hasAuthored
                                                  {
                                                      fail BadParameterError{"The scene has no camera of its own"}
                                                  }

                                                  deref provider.camera = summary.authored
                                              }
                                              else
                                              {
                                                  provider.camera.fit(summary.bounds)
                                              }

                                              let change = provider.cameraChanged()
                                              if receive
                                              {
                                                  try receive(change)
                                              }
                                          }})
            bindings.add(Commands.Binding{spec: SceneStats,
                                          invoke: func|provider = me|(name, arguments, receive) fail
                                          {
                                              try requireNoArguments(name, arguments)
                                              if receive
                                              {
                                                  try receive((unwrap provider.summary).counts)
                                              }
                                          }})
            bindings.add(Commands.Binding{spec: SceneLights,
                                          invoke: func|provider = me|(name, arguments, receive) fail
                                          {
                                              try requireNoArguments(name, arguments)
                                              if receive
                                              {
                                                  try receive(SceneLightList{lights: (unwrap provider.summary).lights})
                                              }
                                          }})
            bindings.add(Commands.Binding{spec: SceneNodes,
                                          invoke: func|provider = me|(_, arguments, receive) fail
                                          {
                                              var input: NodeListArguments
                                              let parsed = try Commands.parse(ref input, arguments)
                                              if parsed.isSet(ref input.count) and (input.count == 0 or input.count > 1000)
                                              {
                                                  fail BadParameterError{"The node count must be from 1 to 1000"}
                                              }

                                              if receive
                                              {
                                                  try receive(sceneNodeList(unwrap provider.summary, input.offset, input.count))
                                              }
                                          }})
        }

        if .summary and .variantChanged
        {
            bindings.add(Commands.Binding{spec: VariantState,
                                          invoke: func|provider = me|(name, arguments, receive) fail
                                          {
                                              try requireNoArguments(name, arguments)
                                              if receive
                                              {
                                                  let shown  = provider.view.currentVariant()
                                                  var report = MaterialVariantReport{variant: shown == NoVariant ? 0_u64 : shown + 1_u64}
                                                  report.variants.add((unwrap provider.summary).variants.toSlice())
                                                  try receive(report)
                                              }
                                          }})
            bindings.add(Commands.Binding{spec: SetVariant,
                                          invoke: func|provider = me|(_, arguments, receive) fail
                                          {
                                              var input: VariantArguments
                                              let parsed = try Commands.parse(ref input, arguments)
                                              if not parsed.isSet(ref input.variant) or input.variant > (unwrap provider.summary).variants.count
                                              {
                                                  fail BadParameterError{"The variant must be from 0 to the number of variants of the scene"}
                                              }

                                              provider.view.setVariant(input.variant == 0 ? NoVariant : cast(u32, input.variant - 1))
                                              let change = provider.variantChanged!()
                                              if receive
                                              {
                                                  try receive(change)
                                              }
                                          }})
        }

        if .summary and .players
        {
            bindings.add(Commands.Binding{spec: AnimationState,
                                          invoke: func|provider = me|(name, arguments, receive) fail
                                          {
                                              try requireNoArguments(name, arguments)
                                              if receive
                                              {
                                                  try receive(animationReport(unwrap provider.summary, unwrap provider.players))
                                              }
                                          }})
            bindings.add(Commands.Binding{spec: SetAnimation,
                                          invoke: func|provider = me|(_, arguments, receive) fail
                                          {
                                              let summary = unwrap provider.summary
                                              let players = unwrap provider.players
                                              var input: AnimationArguments
                                              let parsed  = try Commands.parse(ref input, arguments)
                                              if input.player == 0 or input.player > players.count + 1
                                              {
                                                  fail BadParameterError{"The player must be from 1 to the next free number"}
                                              }

                                              if parsed.isSet(ref input.clip) and input.clip > summary.clips.count
                                              {
                                                  fail BadParameterError{"The scene has no such clip"}
                                              }

                                              if parsed.isSet(ref input.weight) and not (input.weight >= 0 and input.weight <= 1)
                                              {
                                                  fail BadParameterError{"The weight must be from 0 to 1"}
                                              }

                                              if parsed.isSet(ref input.time) and not (input.time >= 0 and Math.isFinite(input.time))
                                              {
                                                  fail BadParameterError{"The time cannot be negative"}
                                              }

                                              if parsed.isSet(ref input.speed) and not Math.isFinite(input.speed)
                                              {
                                                  fail BadParameterError{"The speed must be a number"}
                                              }

                                              // The change is made on a copy, which the host may refuse, and kept only when it is accepted.
                                              var next: Array!{AnimationPlayer}
                                              next.add(players.toSlice())
                                              if input.player == next.count + 1
                                              {
                                                  next.add(AnimationPlayer{})
                                              }

                                              let player = ref next[input.player - 1]
                                              if parsed.isSet(ref input.clip)
                                              {
                                                  player.clip = input.clip == 0 ? NoAnimation : cast(u32, input.clip - 1)
                                                  if not parsed.isSet(ref input.time)
                                                  {
                                                      player.time = 0
                                                  }
                                              }

                                              if parsed.isSet(ref input.time)
                                              {
                                                  player.time = input.time
                                              }

                                              if parsed.isSet(ref input.speed)
                                              {
                                                  player.speed = input.speed
                                              }

                                              if parsed.isSet(ref input.weight)
                                              {
                                                  player.weight = input.weight
                                              }

                                              if parsed.isSet(ref input.looping)
                                              {
                                                  player.looping = input.looping
                                              }

                                              if parsed.isSet(ref input.paused)
                                              {
                                                  player.paused = input.paused
                                              }

                                              let nextPlayers = next.toSlice()
                                              if provider.acceptPlayers
                                              {
                                                  try provider.acceptPlayers(nextPlayers)
                                              }

                                              players.clear()
                                              players.add(nextPlayers)
                                              provider.view.setAnimation(players.toSlice())
                                              if receive
                                              {
                                                  try receive(animationReport(summary, players))
                                              }
                                          }})
        }

        try catalog.join(target, label, bindings.toSlice())
    }
}

private func sceneCounts(scene: *const Scene, bounds: Bounds)->SceneCounts
{
    var result: #returntype
    result.nodes             = scene.nodes.count
    result.roots             = scene.roots.count
    result.meshes            = scene.meshes.count
    result.materials         = scene.materials.count
    result.textures          = scene.textures.count
    result.images            = scene.images.count
    result.lights            = scene.lights.count
    result.decals            = scene.decals.count
    result.waterSurfaces     = scene.waterSurfaces.count
    result.cameras           = scene.cameras.count
    result.skins             = scene.skins.count
    result.animations        = scene.animations.count
    result.variants          = scene.variants.count
    result.skippedPrimitives = scene.skippedPrimitives
    for node in scene.nodes where node.mesh < scene.meshes.count
    {
        result.meshPlacements += node.placementCount()
    }

    for mesh in scene.meshes
    {
        result.primitives += mesh.primitives.count
        for primitive in mesh.primitives
        {
            result.triangles += primitive.indices.count / 3
        }

        for ref marks in mesh.marks
        {
            switch marks.kind
            {
            case .Points: result.points += marks.count()
            case .Lines:  result.lines += marks.count()
            }
        }
    }

    if not bounds.isEmpty()
    {
        result.boundsMin = bounds.min
        result.boundsMax = bounds.max
    }

    return result
}

private func sceneNodeList(summary: *const SceneSummary, offset, count: u64)->SceneNodeList
{
    var result: #returntype
    result.total = summary.nodes.count
    var index = offset
    while index < summary.nodes.count and result.nodes.count < count
    {
        result.nodes.add(summary.nodes[index])
        index += 1
    }

    return result
}

private func animationReport(summary: *const SceneSummary, players: *const Array!{AnimationPlayer})->AnimationReport
{
    var result: #returntype
    result.clips.add(summary.clips.toSlice())
    for player, index in deref players
    {
        result.players.add({index + 1, player.clip == NoAnimation ? 0 : cast(u64, player.clip) + 1, player.time, player.speed,
                            player.weight, player.looping, player.paused})
    }

    return result
}
