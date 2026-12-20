#global private

using Core

// An admitted asset upload must reach the GPU even if the application stops submitting frames.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu:  IDevice = device
    let data: [4] u8  = [2, 4, 6, 8]
    device.captureTransfers = true
    let buffer = expect gpu.createBuffer({size: data.count, usage: .Storage}, data)
    defer gpu.destroyBuffer(buffer)
    device.captureTransfers = false
    let sequence = device.streamSequence
    Swag.require(sequence > 0 and not device.streamDone(sequence))
    device.sealStreamBatch()

    var clock: Time.Stopwatch
    clock.start()
    while not device.streamDone(sequence) and clock.elapsedMilliseconds() < 60_000
    {
        device.collectStreamTransfers()
        Threading.Thread.sleep(1_ms)
    }

    Swag.require(device.streamDone(sequence), "an asset transfer waited for a draw submission")
}
