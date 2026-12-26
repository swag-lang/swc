#global public

using Core, Core.Math

// The table of Linearly Transformed Cosines that integrates the GGX lobe over area lights.
//
// A linearly transformed cosine (Heitz, Dupuy, Hill and Neubelt, "Real-Time Polygonal-Light
// Shading with Linearly Transformed Cosines", SIGGRAPH 2016) is the clamped cosine distribution
// over the hemisphere, transformed by a 3 by 3 matrix. For each view angle and roughness, the
// table holds the inverse of the matrix whose distribution best fits the GGX lobe times the
// cosine, normalized: moved into the frame of the cosine by that inverse, a polygon, a disk or a
// sphere has a closed-form integral, which is the share of the lobe it covers. The magnitude of
// the lobe and its Fresnel split come from the split-sum table of [[Prism.Environment]], the same
// integral.
//
// The shaders of `shaders/lights.swg` read the table from the texture
// [[Prism.LtcTable.createTexture]] makes, with four fetches and a bilinear blend of their own, so
// that no device needs to filter 32-bit floats.
//
// The table was fitted for Prism by `tools/std/prism/fit-ltc.py`, from no third-party data; the README
// beside the file records how. Row `j` is the view angle whose cosine is `1 - (j / 63)^2`,
// column `i` the perceptual roughness `i / 63`, and each entry the inverse matrix divided by its
// middle element, as the elements m00, m02, m20 and m22 of column vectors.
struct LtcTable {}

impl LtcTable
{
    // Entries along each side of the table.
    const Size = 64_u32

    private const TableBytes = #include("tables/ltc.ggx.bin")

    // Returns the entries of the table, four floats each, roughness fastest.
    func entries()->[..] const f32
    {
        let bytes = cast([..] const u8, TableBytes)
        return Swag.makeSlice(cast([*] const f32, bytes.buffer), bytes.count / 4)
    }

    // Creates the table on `device` as a [[Prism.LtcTable.Size]] square `Rgba32Float` texture.
    //
    // The caller owns the texture and destroys it with the device.
    func createTexture(device: IDevice)->TextureHandle fail
    {
        let bytes = cast([..] const u8, TableBytes)
        return try device.createTexture({width: Size, height: Size, format: .Rgba32Float, mipmaps: false}, bytes)
    }
}
