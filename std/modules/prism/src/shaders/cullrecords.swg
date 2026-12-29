#global internal
#global namespace Shading

// The culling record packs the bounds alongside the mesh index and flags.
#[Swag.Inline]
func cullRecordAt(binding, slot: u32)->struct {center, extent: F32x4}
{
    let location = drawRecordLocation(binding, slot)
    let records  = bufferAt!{F32x4}(location.x)
    let first    = location.y * 2
    return {records[first], records[first + 1]}
}
