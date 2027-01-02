#global public

using Core, Core.Math

// What a new scene and a new environment ask of the renderer of a [[Prism.View]] before the next
// frame: the extraction of the scene, which the frame runs in its world job, and its upload and
// the environment's bake and the material variant, which the frame runs as a job of the device beside it. What no frame
// ran, the view's thread runs in place.
internal struct ViewSceneWork
{
    scene:       maybe *const Scene     // The scene to extract and upload, or null.
    sceneOwner:  Shared!{Scene}         // Keeps the pixels available to deferred cooks.
    cameraScene: maybe *const Scene
    eye: Vector3
    allViews: bool
    distanceChecked: bool     // Whether nextWorld already checked the camera's distance blocks.
    distanceNeeded:  bool     // Result of that check, reused by the world job.
    settings:    RenderSettings         // The settings `scene` uploads with.
    cookGeneration: u64                 // The view cook counters this upload reports to.
    environment: Pixel.Image            // The environment to bake, when `relight`.
    options:     EnvironmentOptions
    relight:     bool
    extractSun:  bool
    shown:       maybe *const Scene     // The scene whose material variant changes, or null.
    variant:     u32      // The variant `shown` takes, after `scene` is uploaded.
    extracted:   bool     // Whether `scene` was extracted.
    applied:     bool     // Whether the upload and the bake ran.
}

internal impl ViewSceneWork
{
    // Reports whether the upload or the bake has yet to run.
    mtd const asksDevice()->bool => (.scene != null or .relight or .shown != null) and not .applied

    // Reports whether everything asked has run.
    mtd const isDone()->bool => not .asksDevice() and (.scene == null or .extracted)

    // Reports whether clips, skins or morph targets can place `scene` apart from its extraction.
    func needsPose(scene: *const Scene)->bool
    {
        if not scene.animations.isEmpty() or not scene.skins.isEmpty()
        {
            return true
        }

        for ref mesh in scene.meshes where mesh.targetCount()
        {
            return true
        }

        return false
    }

    // Extracts the new scene, if any, into the world `worlds` poses.
    mtd extract(worlds: *ViewWorlds, profiler: *FrameProfiler)
    {
        let scene = .scene
        if not scene or .extracted
        {
            if let scene = .cameraScene where .distanceChecked ? .distanceNeeded : worlds.extracted.needsDistanceUpdate(scene, .eye, .allViews)
            {
                worlds.extracted.updateDistanceBlocks(scene, .eye, .allViews)
            }

            .distanceChecked = false
            return
        }

        let extracting = profiler.beginJob("extract")
        defer profiler.endJob(extracting)
        worlds.rig  = {}
        worlds.pose = {}

        // The extraction already places everything at rest. A rig copies each placement, which a
        // scene without anything to pose never reads.
        if not needsPose(scene)
        {
            worlds.extracted.extractCameraScene(scene, .eye, .allViews)
        }
        else
        {
            worlds.extracted.extract(scene)
            worlds.rig  = AnimationRig.create(scene)
            worlds.pose = AnimationInstance.create(ref worlds.rig)
            worlds.pose.bind(ref worlds.extracted)
        }

        worlds.posed = false
        .extracted   = true
    }

    // Uploads the new scene and bakes the new environment, once no frame reads what they replace,
    // and returns why they failed, or an empty string.
    mtd apply(renderer: *Renderer, view: *View, vulkan: *VulkanDevice, swappedPipelines: *u32)->String
    {
        // A scene enters whole: its replacement cannot stop halfway for a pipeline.
        let later = vulkan.leavePipelinesToLanes(false)
        defer discard vulkan.leavePipelinesToLanes(later)
        .applied = true
        var result: #returntype
        if let scene = .scene
        {
            let uploading = renderer.profiler().beginJob("upload")
            renderer.settings = .settings
            renderer.cookGeneration = .cookGeneration
            catch renderer.uploadScene(scene, profileParent: uploading, sharedScene: .sceneOwner) as error
            {
                result = Format.toString("cannot upload the scene: %", Errors.message(error))
            }

            renderer.profiler().endJob(uploading)
        }

        if let shown = .shown where result.isEmpty()
        {
            catch renderer.applyVariant(shown, .variant) as error
            {
                result = Format.toString("cannot show the material variant: %", Errors.message(error))
            }
        }

        if .relight
        {
            let baking = renderer.profiler().beginJob("environment")
            catch renderer.useEnvironment(.environment, .options, extractSun: .extractSun) as error
            {
                result = Format.toString("cannot use the environment: %", Errors.message(error))
            }

            renderer.profiler().endJob(baking)
        }

        // A completed shader cook can replace a mask fallback meanwhile. Redraw its depth before
        // trusting tiles produced by the previous pipeline.
        if view.fallbacks and fallbacksChanged(vulkan, swappedPipelines)
        {
            renderer.shadows.renewsViews = true
        }

        return result
    }
}

// The world of one frame slot of a [[Prism.View]], and the hand-off that relays the producer's
// world into it.
#[Swag.NoCopy]
private struct ViewWorldSlot
{
    world:  RenderWorld
    serial: u64
    relay:  WorldHandoff     // Carries the changes of the producer's world since the slot's last frame.
    relayed: bool            // Whether `world` and `relay` hold anything.
}

// The worlds the thread of a [[Prism.View]] draws, and what fills them.
//
// A producer changes one world: the view poses `extracted` with its players, or a program's
// thread changes its own and hands it over into `mirror`. Each frame draws the world of its slot,
// which its own hand-off brings to the producer's world by the slots changed since the slot's
// last frame, so that a frame may still read its world while the next frame's slot takes the
// producer's changes. The slot worlds continue the producer's change log, so the renderer follows
// the changes from one slot to the next instead of comparing every instance.
//
// Nothing changes the extracted world of a scene without anything to pose: every frame draws it
// directly, and the slots hold nothing.
#[Swag.NoCopy]
internal struct ViewWorlds
{
    extracted: RenderWorld             // Extracted from the view's scene and posed by `players`.
    mirror:    RenderWorld             // What the attached hand-off carried.
    mirrorTick: SimulationTick         // Tick of the last packet applied to the mirror.
    source:    maybe *WorldHandoff     // Hand-off `mirror` follows; only compared, never read.
    slots:     [2] ViewWorldSlot       // What the frames draw, by frame slot.
    slot:      u32                     // Slot of the last frame.
    rig:       AnimationRig
    pose:      AnimationInstance
    players:   Array!{AnimationPlayer}
    posed:     bool     // Whether `extracted` holds the pose of `players`.
    still:     bool     // Whether nothing can pose the scene of `extracted`.
    received:  u64      // Hand-offs applied to `mirror`.
}

internal impl ViewWorlds
{
    // Returns the world the producer changes: the mirror of the attached hand-off, or the
    // extracted world.
    mtd world(mirrored: bool)->*RenderWorld => mirrored ? ref .mirror : ref .extracted

    // Moves to the slot of the next frame, which extracts the scene that `work` names, if any, and
    // returns the world that this frame draws.
    //
    // A frame in flight may still read the world that an extraction replaces, or the slots that a
    // still scene leaves without use: `renderer` finishes it first.
    mtd nextWorld(renderer: *Renderer, mirrored: bool, work: *ViewSceneWork)->*RenderWorld
    {
        if let scene = work.scene where not work.extracted
        {
            renderer.finishFrames()
            .still = not ViewSceneWork.needsPose(scene)
        }
        else if let scene = work.cameraScene
        {
            work.distanceChecked = true
            work.distanceNeeded = .extracted.needsDistanceUpdate(scene, work.eye, work.allViews)
            if work.distanceNeeded
            {
                // The previous submission can still read this view's direct world.
                renderer.finishFrames()
            }
        }

        .slot = (.slot + 1) % cast(u32, .slots.count)
        if mirrored or not .still
        {
            return ref .slots[.slot].world
        }

        for ref slot in .slots where slot.relayed
        {
            renderer.finishFrames()
            slot.world   = {}
            slot.relay   = {}
            slot.relayed = false
        }

        return ref .extracted
    }

    // Brings the world of the frame's slot up to date, as the first job of the frame's graph:
    // applies to `mirror` what the hand-off attached to `view` carried since the frame before, or
    // poses `extracted` with the players when they changed, then relays that world into the
    // slot's, unless the frame draws it directly. The optional output receives the published tick associated with the prepared world.
    mtd prepare(view: *View, renderer: *Renderer, mirrored: bool, simulationTick: maybe *SimulationTick = null)
        where .source keeps view
        where ends .mirror.casters
        where ends .mirror.materials
        where ends .pose.players
    {
        let profiler = renderer.profiler()
        if mirrored
        {
            let receiving = profiler.beginJob("receive")
            defer profiler.endJob(receiving)
            Sync.scopedLock(ref view.handoffMutex)
            if let handoff = view.handoff
            {
                // Another hand-off starts from its next whole copy, not from what this one carried.
                if handoff != .source
                {
                    .mirror.clear()
                    .mirrorTick = {}
                    .source     = handoff
                }

                .received += handoff.receiveForRender(ref .mirror, ref .mirrorTick)
            }
        }
        else if not .posed
        {
            // Without players the scene takes its rest pose.
            let animating = profiler.beginJob("animation")
            .pose.players.clear()
            .pose.players.add(.players.toSlice())
            .pose.evaluate(ref .extracted)
            profiler.endJob(animating)
            .posed = true
        }

        // The slot takes what the producer changed since the slot's last frame.
        if mirrored or not .still
        {
            let relaying = profiler.beginJob("relay")
            let target   = ref .slots[.slot]
            discard target.relay.publish(.world(mirrored))
            discard target.relay.receiveForRender(ref target.world)
            target.relayed = true
            profiler.endJob(relaying)
        }

        if simulationTick
        {
            deref simulationTick = mirrored ? .mirrorTick : SimulationTick{}
        }
    }
}
