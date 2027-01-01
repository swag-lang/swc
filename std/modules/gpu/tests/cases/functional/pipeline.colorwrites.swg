#global private
#global #[Swag.StrictSafety]

using Core, Gpu.Vulkan

// Pipeline preparation must keep variants with different attachment masks distinct.
#test
{
    var first, second: VulkanPipelineState
    first.colorWriteMasks = [.All, .None, .All, .All]
    second.colorWriteMasks = first.colorWriteMasks
    Swag.require(first.matches(ref second))
    second.colorWriteMasks[1] = .All
    Swag.require(not first.matches(ref second))

    var desc = PipelineDesc{}
    desc.attachmentWriteMasks = [.Red, .Green, .All, .All]
    desc.colorWriteMask = .Red | .Blue
    Swag.require(desc.writtenChannels(0) == .Red and desc.writtenChannels(1) == .None)
    Swag.require(desc.usesIndependentColorWrites())
    desc.attachments = {colorCount: 1, samples: 1}
    Swag.require(not desc.usesIndependentColorWrites())
    desc.attachments.colorCount = 2
    Swag.require(desc.usesIndependentColorWrites())
    desc.colorWrite = false
    Swag.require(desc.writtenChannels(0) == .None and desc.writtenChannels(2) == .None)
    Swag.require(not desc.usesIndependentColorWrites())
    desc.colorWrite = true
    desc.attachments.noColor = true
    Swag.require(not desc.usesIndependentColorWrites())
}
