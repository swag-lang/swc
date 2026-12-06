#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The shared loop-filter parameters allow the chroma job to run independently.
#test
{
    var serial: PlanarFrame
    serial.resize(520, 200)
    let planes: [3] [*] u8 = [serial.luma.storage(), serial.chromaB.storage(), serial.chromaR.storage()]
    let widths  = [serial.strideLuma, serial.strideChroma, serial.strideChroma]
    let heights = [200_u32, 100, 100]
    for plane in 3_u32
    {
        for row in heights[plane]
        {
            let value = cast(u8, 92 + plane * 24 + ((row / 32) & 1) * 12)
            Memory.set(planes[plane] + cast(u64, row) * widths[plane], value, widths[plane])
        }
    }

    var threaded = serial
    let filter   = Vp9.LoopFilter{level: 24, sharpness: 3}
    Vp9.filterKeyPicture(ref serial, 65, 25, ref filter)
    Vp9.filterKeyPicture(ref threaded, 65, 25, ref filter, workers: 2)
    Swag.require(serial.luma[32 * serial.strideLuma] != 104)
    Swag.require(serial.chromaB[32 * serial.strideChroma] != 128)
    Swag.require(serial.chromaR[32 * serial.strideChroma] != 152)
    Swag.require(Memory.compare(serial.luma.storage(), threaded.luma.storage(), serial.luma.count) == 0)
    Swag.require(Memory.compare(serial.chromaB.storage(), threaded.chromaB.storage(), serial.chromaB.count) == 0)
    Swag.require(Memory.compare(serial.chromaR.storage(), threaded.chromaR.storage(), serial.chromaR.count) == 0)
}
