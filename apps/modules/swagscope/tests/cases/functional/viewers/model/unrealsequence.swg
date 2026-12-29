#global private

using Core, Viewers.Model.Unreal

// A float channel uses a padded tangent-weight mode before the key's interpolation byte.
func sequenceCurve(interpolation: u8, end: s32 = 200, channelRate: s32 = 60000)->Array!{u8}
{
    var bytes: Array!{u8}
    var curve = ByteStream.openWrite(ref bytes)
    curve.writeLittleEndian(4_u8)
    curve.writeLittleEndian(4_u8)
    curve.writeLittleEndian(4_u32)
    curve.writeLittleEndian(2_u32)
    curve.writeLittleEndian(-100_s32)
    curve.writeLittleEndian(end)
    curve.writeLittleEndian(28_u32)
    curve.writeLittleEndian(2_u32)
    for value in [2_f32, 6_f32]
    {
        curve.writeLittleEndian(value)
        for _ in 4
        {
            curve.writeLittleEndian(0_f32)
        }
        curve.writeLittleEndian(0_u32)     // Tangent weight mode and padding.
        curve.writeLittleEndian(interpolation)
        curve.writeLittleEndian(0_u8)      // Tangent mode.
        curve.writeLittleEndian(0_u16)
    }
    curve.writeLittleEndian(0_f32)
    curve.writeLittleEndian(0_u32)
    curve.writeLittleEndian(channelRate)
    curve.writeLittleEndian(1_s32)
    return #move bytes
}

#test
{
    for mode in [0_u8, 1_u8]
    {
        let bytes = sequenceCurve(mode)
        var reader = Archive{bytes: bytes.toSlice()}
        let sampler = expect readSequenceFloatCurve(ref reader, {-100, 300}, 0.01)
        Swag.require(sampler.interpolation == (mode ? Prism.Interpolation.Step : Prism.Interpolation.Linear))
        Swag.require(Slice.equals(sampler.times.toSlice(), [0_f32, 3_f32, 4_f32]))
        Swag.require(Slice.equals(sampler.values.toSlice(), [2_f32, 6_f32, 6_f32]))
    }
}

#test
{
    for variant in 4
    {
        let bytes = sequenceCurve(variant == 0 ? 2 : 0, variant == 1 ? -100 : 200, variant == 3 ? 0 : 60000)
        let raw = bytes.toSlice()
        var reader = Archive{bytes: variant == 2 ? raw[until raw.count - 2] : raw}
        var rejected = false
        catch
        {
            discard try readSequenceFloatCurve(ref reader, {-100, 300}, 0.01)
        }
        {
            rejected = true
        }
        Swag.require(rejected)
    }
}
