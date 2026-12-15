#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// A frame takes the next slot and waits only for the frame that last used it, on every queue the
// frame submitted to.
#test
{
    var device: RecordingDevice
    device.holdQueues = true
    let gpu:   IDevice = ref device
    var frames         = FrameRing.create(2)
    var empty: CommandList
    empty.declareExplicit()

    func submitFrame(gpu: IDevice, frames: *FrameRing, empty: *const CommandList, queue: QueueKind)
    {
        let lists: [1] *const CommandList = [empty]
        frames.track(expect gpu.submit(SubmitDesc{queue: queue, lists: lists}))
    }

    // Two frames fill the ring without waiting.
    Swag.require((expect frames.begin(gpu)) == 0)
    submitFrame(gpu, ref frames, ref empty, .Graphics)
    submitFrame(gpu, ref frames, ref empty, .Transfer)
    Swag.require((expect frames.begin(gpu)) == 1)
    submitFrame(gpu, ref frames, ref empty, .Graphics)
    Swag.require(device.waited == 0)

    // The third frame reuses slot zero, so it waits for both queues of the first frame, and the
    // second frame is still in flight.
    let first = SubmitTicket{.Graphics, 1}
    Swag.require(not gpu.isComplete(first))
    Swag.require((expect frames.begin(gpu)) == 0)
    Swag.require(device.waited == 2 and gpu.isComplete(first) and gpu.isComplete({.Transfer, 1}))
    Swag.require(not gpu.isComplete({.Graphics, 2}))
    Swag.require(frames.frameCount() == 3 and frames.count() == 2)

    // A ticket already complete costs no wait.
    device.completeAll()
    Swag.require((expect frames.begin(gpu)) == 1 and device.waited == 2)
    expect frames.waitIdle(gpu)
}

// An upload ring hands out aligned ranges of the region of the current slot, fails when the
// frame stages more than the region holds, and flushes only what was written since the last flush.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var ring = expect UploadRing.create(gpu, 256, 2)

    ring.begin(1)
    let first  = expect ring.allocate(10)
    let second = expect ring.allocate(16, 64)
    Swag.require(first.offset == 256 and first.bytes.count == 10)
    Swag.require(second.offset == 256 + 64 and ring.usedBytes() == 80)
    first.bytes[0] = 42
    Swag.require((expect gpu.mapBuffer(first.buffer))[256] == 42)

    expect ring.flush()
    expect ring.flush()
    Swag.require(device.flushes == 1)

    var error: Swag.Error
    discard catch ring.allocate(200) into error
    Swag.require(Errors.message(error.value()) == "the upload ring region of this frame is full")

    // Staged bytes reach a texture through a copy recorded after the flush.
    let texture = expect gpu.createTexture({width: 2, height: 2, format: .Rgba8, mipmaps: false}, [])
    ring.begin(0)
    let texels = expect ring.allocate(16)
    Memory.set(texels.bytes.buffer, 255, 16)
    expect ring.flush()
    var commands: CommandList
    commands.declareExplicit()
    commands.barrier(Barrier.ofTexture(texture, .ShaderRead, .CopyDest))
    commands.copyBufferToTexture(texels.buffer, texels.offset, {texture})
    commands.barrier(Barrier.ofTexture(texture, .CopyDest, .ShaderRead))
    let lists: [1] *const CommandList = [ref commands]
    let ticket = expect gpu.submit(SubmitDesc{queue: .Transfer, lists: lists})
    Swag.require(ticket.queue == .Transfer and device.flushes == 2)
    Swag.require(device.submissions.back().commands[0].kind == .CopyBufferToTexture)
}
