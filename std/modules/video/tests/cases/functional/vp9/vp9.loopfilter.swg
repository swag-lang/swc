#global private

using Core

// A flat edge at column 32 uses the wider filter and adjusts three samples on each side.
#test
{
    var frame: Vp9.Surface
    frame.resize(64, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 32)
        Memory.set(pixels + 32, 108, 32)
    }

    var grid = vp9FilterGrid(8, 1, transform: 0, level: 24)
    Vp9.filterFrame(ref frame, ref grid, sharpness: 0, workers: 1)
    const Expected = [100_u8, 101, 102, 103, 105, 106, 107, 108]
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 28
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + 8])
        Swag.require(decoded == Expected)
    }
}

// A flat 16x16 transform edge filters seven samples on each side.
#test
{
    var frame: Vp9.Surface
    frame.resize(32, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 16)
        Memory.set(pixels + 16, 116, 16)
    }

    var grid = vp9FilterGrid(4, 1, transform: 2, level: 24)
    Vp9.filterFrame(ref frame, ref grid, sharpness: 0, workers: 1)
    const Expected = [100_u8, 101, 102, 103, 104, 105, 106, 107, 109, 110, 111, 112, 113, 114, 115, 116]
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 8
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + Expected.count])
        Swag.require(decoded == Expected)
    }
}

// A narrow horizontal group preserves rejected and sharp side samples independently.
#test
{
    const Samples: [8, 8] u8 = [[100, 112, 108, 30, 200, 4, 254, 0],
                                [100, 112, 106, 30, 100, 4, 254, 0],
                                [100, 112, 108, 30, 100, 0, 255, 24],
                                [100, 112, 100, 30, 100, 4, 255, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0],
                                [112, 100, 116, 230, 112, 0, 255, 0],
                                [112, 100, 112, 230, 112, 0, 250, 0]]
    const Expected: [8, 8] u8 = [[100, 112, 108, 30, 200, 4, 254, 0],
                                 [100, 112, 106, 30, 100, 4, 254, 0],
                                 [103, 110, 108, 30, 100, 0, 254, 24],
                                 [104, 107, 104, 30, 100, 2, 253, 3],
                                 [107, 104, 108, 230, 112, 1, 252, 0],
                                 [109, 102, 112, 230, 112, 0, 251, 0],
                                 [112, 100, 116, 230, 112, 0, 255, 0],
                                 [112, 100, 112, 230, 112, 0, 250, 0]]
    var frame: Vp9.Surface
    frame.resize(8, 8)
    for row in 8_u64
    {
        for column in 8_u64
        {
            frame.luma[row * frame.strideLuma + column] = Samples[row, column]
        }
    }

    let limits = Vp9.loopThresholds(24, sharpness: 0)
    Vp9.filterHorizontal!{u8, 4}(Vp9.PlaneRows!{u8}{frame.luma.toSlice(), frame.strideLuma}, 0, 4, ref limits)
    for row in 8_u64
    {
        for column in 8_u64
        {
            Swag.require(frame.luma[row * frame.strideLuma + column] == Expected[row, column])
        }
    }
}

// A clipped chroma edge filters four rows without changing inactive lanes or padding.
#test
{
    const Samples: [4, 8] u8 = [[100, 100, 100, 100, 112, 112, 112, 112],
                                [108, 106, 108, 100, 112, 112, 116, 112],
                                [30, 30, 30, 30, 230, 230, 230, 230],
                                [0, 0, 24, 0, 0, 0, 0, 0]]
    const Expected: [4, 8] u8 = [[100, 100, 103, 104, 107, 109, 112, 112],
                                 [108, 106, 108, 104, 108, 112, 116, 112],
                                 [30, 30, 30, 30, 230, 230, 230, 230],
                                 [0, 0, 24, 3, 0, 0, 0, 0]]
    const Padding = 104_u8
    var frame: Vp9.Surface
    frame.resize(32, 16)
    Memory.set(frame.chromaB.storage(), Padding, frame.chromaB.count)
    Memory.set(frame.chromaR.storage(), 73, frame.chromaR.count)
    for row in 4_u64
    {
        for column in 8_u64
        {
            frame.chromaB[row * frame.strideChroma + column + 4] = Samples[row, column]
        }
    }

    let limits = Vp9.loopThresholds(24, sharpness: 0)
    Vp9.filterVertical!{u8, 4}(Vp9.PlaneRows!{u8}{frame.chromaB.toSlice(), frame.strideChroma}, 8, 0, ref limits)
    for sample in frame.chromaB.count
    {
        let row    = sample / frame.strideChroma
        let column = sample % frame.strideChroma
        let value  = row < 4 and column >= 4 and column < 12 ? Expected[row, column - 4] : Padding
        Swag.require(frame.chromaB[sample] == value and frame.chromaR[sample] == 73)
    }
}

// Sharpness limits protect local contrast near a transform edge.
#test
{
    const Samples = [100_u8, 100, 104, 104, 108, 108, 108, 108]
    var frame: Vp9.Surface
    frame.resize(64, 8)
    for row in 8_u64
    {
        let pixels = frame.luma.storage() + row * frame.strideLuma
        Memory.set(pixels, 100, 32)
        Memory.set(pixels + 32, 108, 32)
        Memory.copy(pixels + 28, Samples.buffer, Samples.count)
    }

    var grid = vp9FilterGrid(8, 1, transform: 0, level: 24)
    Vp9.filterFrame(ref frame, ref grid, sharpness: 7, workers: 1)
    for row in 8_u64
    {
        let at      = row * frame.strideLuma + 28
        let decoded = cast([..] const u8, frame.luma.toSlice()[at until at + Samples.count])
        Swag.require(decoded == Samples)
    }
}

// Four rows of a vertical eight-wide edge can be flat, narrow, or rejected independently.
// The two groups lie in blocks with distinct thresholds.
#test
{
    const Samples: [8, 8] u8 = [[100, 108, 108, 30, 99, 254, 200, 0],
                                [100, 108, 106, 30, 100, 254, 100, 0],
                                [100, 108, 108, 30, 101, 255, 100, 24],
                                [100, 108, 100, 30, 100, 255, 100, 0],
                                [108, 100, 112, 230, 112, 250, 112, 0],
                                [108, 100, 112, 230, 111, 250, 112, 0],
                                [108, 100, 116, 230, 113, 255, 112, 0],
                                [108, 100, 112, 230, 112, 250, 112, 0]]
    const Expected: [8, 8] u8 = [[100, 108, 108, 30, 99, 254, 200, 0],
                                 [101, 107, 106, 30, 100, 254, 100, 0],
                                 [102, 106, 108, 30, 101, 254, 100, 24],
                                 [103, 105, 104, 30, 100, 253, 100, 0],
                                 [105, 103, 108, 230, 112, 252, 112, 0],
                                 [106, 102, 112, 230, 111, 251, 112, 0],
                                 [107, 101, 116, 230, 113, 255, 112, 0],
                                 [108, 100, 112, 230, 112, 250, 112, 0]]
    const Padding = 101_u8
    var frame: Vp9.Surface
    frame.resize(16, 16)
    Memory.set(frame.luma.storage(), Padding, frame.luma.count)
    for row in 8_u64
    {
        for column in 8_u64
        {
            let line = column < 4 ? column : column + 4
            frame.luma[line * frame.strideLuma + row + 4] = Samples[row, column]
        }
    }

    let limits = [Vp9.loopThresholds(24, sharpness: 0), Vp9.loopThresholds(8, sharpness: 0)]
    for ref limit, index in limits
    {
        Vp9.filterVertical!{u8, 8}(Vp9.PlaneRows!{u8}{frame.luma.toSlice(), frame.strideLuma}, 8, cast(u64, 8 * index), limit)
    }

    for sample in frame.luma.count
    {
        let row    = sample / frame.strideLuma
        let column = sample % frame.strideLuma
        let lane   = row < 8 ? row : row - 4
        let inside = column >= 4 and column < 12 and (row & 7) < 4
        let value  = inside ? Expected[column - 4, lane] : Padding
        Swag.require(frame.luma[sample] == value)
    }
}

// The shared loop-filter parameters allow the chroma job to run independently.
#test
{
    var serial: Vp9.Surface
    serial.resize(576, 256)
    let planes: [3] [*] u8 = [serial.luma.storage(), serial.chromaB.storage(), serial.chromaR.storage()]
    let widths  = [serial.strideLuma, serial.strideChroma, serial.strideChroma]
    let heights = [256_u32, 128, 128]
    for plane in 3_u32
    {
        for row in heights[plane]
        {
            let value = cast(u8, 92 + plane * 24 + ((row / 32) & 1) * 12)
            Memory.set(planes[plane] + cast(u64, row) * widths[plane], value, widths[plane])
        }
    }

    var threaded = serial
    var grid     = vp9FilterGrid(65, 25, transform: 0, level: 24)
    Vp9.filterFrame(ref serial, ref grid, sharpness: 3, workers: 1)
    Vp9.filterFrame(ref threaded, ref grid, sharpness: 3, workers: 2)
    Swag.require(serial.luma[32 * serial.strideLuma] != 104)
    Swag.require(serial.chromaB[32 * serial.strideChroma] != 128)
    Swag.require(serial.chromaR[32 * serial.strideChroma] != 152)
    Swag.require(Memory.compare(serial.luma.storage(), threaded.luma.storage(), serial.luma.count) == 0)
    Swag.require(Memory.compare(serial.chromaB.storage(), threaded.chromaB.storage(), serial.chromaB.count) == 0)
    Swag.require(Memory.compare(serial.chromaR.storage(), threaded.chromaR.storage(), serial.chromaR.count) == 0)
}
