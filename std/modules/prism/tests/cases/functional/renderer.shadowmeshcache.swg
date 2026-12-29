#global private

using Core

// Looks up the two windings with one view's prepared state, as the shadow cluster cut does.
func shadowMeshWithBias(renderer: *Renderer, device: *RecordingDevice, key: ShaderKey,
                        view: RenderViewHandle, depth, slope: f32)->PipelineHandle
{
    var state: maybe *RenderViewState
    if view.isValid()
    {
        state = renderer.views[view.slot - 1].state
        swap(ref renderer.viewState, unwrap state)
        renderer.activeView = view
    }

    defer
    {
        if state
        {
            renderer.activeView = {}
            swap(ref renderer.viewState, state)
        }
    }

    renderer.settings.shadows.depthBias = depth
    renderer.settings.shadows.slopeBias = slope
    expect renderer.refreshShadowBias()
    let slot = expect renderer.meshPipelineOfKey(key)
    var mirrored = key
    mirrored.bits |= ShaderKey.MirroredBit
    let mirroredSlot = expect renderer.meshPipelineOfKey(mirrored)
    let cache = renderer.usesViewShadowMeshPipelines() ? ref renderer.viewState.shadowMeshPipelines : ref renderer.meshPipelines
    let pipeline = cache.handle(slot)
    let recorded = device.pipeline(pipeline.id)
    Swag.require(mirroredSlot != slot and cache.canonicalIndex(mirroredSlot) == slot and cache.handle(mirroredSlot) == pipeline)
    Swag.require(recorded.mesh and recorded.dynamicDepthBias == device.featureSet.dynamicDepthBias)
    Swag.require(recorded.depthBias == (recorded.dynamicDepthBias ? 0 : depth))
    Swag.require(recorded.slopeBias == (recorded.dynamicDepthBias ? 0 : slope))
    return pipeline
}

// Bias changes replace a baked pipeline once and keep its mirrored alias and other views valid.
// Devices that send bias with the draw can share one pipeline for all the views.
#test
{
    for dynamicBias in [false, true]
    {
        var device: RecordingDevice
        device.featureSet.meshShaders = true
        device.featureSet.maxPushConstantBytes = 256
        device.featureSet.dynamicFrontFace = true
        device.featureSet.dynamicDepthBias = dynamicBias
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
        let key = ShaderKey.forPass(0, .Shadow, false, false)

        let original = shadowMeshWithBias(ref renderer, ref device, key, {}, 1, 2)
        let updated  = shadowMeshWithBias(ref renderer, ref device, key, {}, 5, 7)
        Swag.require((original == updated) == dynamicBias)

        let a = renderer.createView()
        let b = renderer.createView()
        let first = shadowMeshWithBias(ref renderer, ref device, key, a, 1, 2)
        let other = shadowMeshWithBias(ref renderer, ref device, key, b, 3, 4)
        Swag.require((first == other) == dynamicBias)
        Swag.require(shadowMeshWithBias(ref renderer, ref device, key, a, 1, 2) == first)
        let changed = shadowMeshWithBias(ref renderer, ref device, key, a, 5, 7)
        Swag.require((first == changed) == dynamicBias)
        Swag.require(shadowMeshWithBias(ref renderer, ref device, key, b, 3, 4) == other)
        Swag.require(shadowMeshWithBias(ref renderer, ref device, key, {}, 5, 7) == updated)
    }
}
