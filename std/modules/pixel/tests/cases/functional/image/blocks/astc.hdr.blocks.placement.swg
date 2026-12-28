#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyAstcHdrPlacementDevice(device)
}

#test
{
    let payload = astcHdrPlacementPayload(15, 11, {})
    let words = expect TextureBlocks.prepareAstcBlocks!{true}(payload.toSlice(), {})
    const Logs = [15_u32, 15, 15, 15, 7, 15, 0, 0, 7]
    for mask, index in Logs
    {
        let record = words[index]
        Swag.require(words[record] != 0 and words[record + 1] == mask)
    }

    let record = words[9]
    Swag.require(words[record] == 0 and words[record + 1] == 0x7E35_8000 and words[record + 2] == 0x3C00_7C00)
    let invalid = words[11]
    Swag.require(words[invalid] == 0 and words[invalid + 1] == 0x0000_3C00 and words[invalid + 2] == 0x3C00_3C00)
}
