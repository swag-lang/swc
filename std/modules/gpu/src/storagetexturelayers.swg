#global internal

using Core

func checkStorageTextureLayers(dimension: TextureDimension, storage: bool, levels, layers, level, first, count: u32) fail
{
    if dimension != .Array2D or not storage or level >= levels or not count or first >= layers or count > layers - first
    {
        fail Errors.BadParameterError{"a restricted storage descriptor needs one mip and a valid layer range of a storage 2D array"}
    }
}
