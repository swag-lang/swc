#global private

using Core

tls var VolumeMapDevice: maybe IDevice

func runVolumeMap(shader: *const Swag.Shader.Code, result: [..] u32, input: [..] const u32,
                  width, height, depth, scalar: u32) fail
{
    try parallelVolumeTransformOn(unwrap VolumeMapDevice, shader, result, input, width, height, depth, scalar)
}

internal func verifyVolumeMapDevice(device: IDevice)
{
    VolumeMapDevice = device
    defer VolumeMapDevice = null
    Swag.registerParallelVolumeTransformProvider(ref runVolumeMap)
    defer Swag.registerParallelVolumeTransformProvider(ref parallelVolumeTransformHardware)

    for shape in [[5_u32, 7, 9], [4, 8, 4], [1, 9, 1], [1, 1, 1], [9, 0, Swag.U32.Max], [9, 9, 0]]
    {
        let grid = Swag.grid3(shape[0], shape[1], shape[2])
        let count = cast(u64, shape[0]) * shape[1] * shape[2]
        let mask = 0xFEDA_BA50_u32
        var source, native, target: [321] u32
        for i in source.count
        {
            source[i] = cast(u32, i) * 1457 + 197
            native[i] = 0xABC0_1234
            target[i] = 0xABC0_1234
        }
        let original = source

        parallel for #cpu |const source, ref native, mask| voxel in grid
        {
            let value = source[voxel.index] ^ mask
            native[voxel.index] = (value & 0xFFFF_FFF0_u32) | voxel.x
        }
        expect parallel for #gpu |const source, ref target, mask| voxel in grid
        {
            let value = source[voxel.index] ^ mask
            target[voxel.index] = (value & 0xFFFF_FFF0_u32) | voxel.x
        }
        Swag.require(Slice.equals(target, native))
        Swag.require(Slice.equals(source, original))

        expect parallel for #gpu |const source, ref target| voxel in grid
        {
            target[voxel.index] = source[voxel.index]
        }
        Swag.require(Slice.equals(target[until count], source[until count]))
        Swag.require(target[count] == 0xABC0_1234)
    }
}
