#global public
#global namespace Canvas
#global #[Swag.StrictSafety]

using Core.Math.Simd

// The images and buffers of a canvas in the push constants of a shader. Each type says what the shader does with them, so the
// compiler refuses to read as a picture what is a buffer, or to write what is only read. Each one takes the four bytes of a number.

// Way to read between the texels of an image, from [[Gpu.Canvas.Frame]].
struct Sampler
{
    internal index: u32     // Place in the table of the device.
}

// Image that a shader of any stage reads between its texels, from [[Gpu.Canvas.Image.sampled]].
struct Sampled
{
    internal index: u32     // Place in the table of the device.
}

// Image that a shader reads and writes by texel, from [[Gpu.Canvas.Image.texels]].
struct Texels!{Format: Swag.Shader.ImageFormat}
{
    internal index: u32     // Place in the table of the device.
}

// Image that a shader only reads, by texel, from [[Gpu.Canvas.Image.constTexels]].
struct ConstTexels!{Format: Swag.Shader.ImageFormat}
{
    internal index: u32     // Place in the table of the device.
}

// Buffer of `T` that a shader reads and writes, from [[Gpu.Canvas.Buffer.elements]].
struct Elements!{T}
{
    internal index: u32     // Place in the table of the device.
}

// Buffer of `T` that a shader only reads, from [[Gpu.Canvas.Buffer.constElements]].
struct ConstElements!{T}
{
    internal index: u32     // Place in the table of the device.
}

impl Sampled
{
    // Returns the color at `uv`, which goes from `0` to `1` over the image.
    #[Swag.Inline]
    mtd const sample(sampler: Sampler, uv: F32x2)->F32x4
    {
        return Swag.Shader.sampleLevel(Swag.Shader.texture2D(0, 0, .index), Swag.Shader.sampler(0, 1, sampler.index), uv, 0)
    }
}

impl Texels
{
    // Returns the image, for the functions of [[Swag.Shader]] on images.
    #[Swag.Inline]
    mtd const image()->*Swag.Shader.Image2D => Swag.Shader.image2D(0, 3, .index, Format)

    // Returns the texel at `at`, which must be in the image.
    #[Swag.Inline]
    mtd const load(at: S32x2)->F32x4 => Swag.Shader.load(.image(), at)

    // Writes the texel at `at`, which must be in the image.
    #[Swag.Inline]
    mtd const store(at: S32x2, value: F32x4)
    {
        Swag.Shader.store(.image(), at, value)
    }
}

impl ConstTexels
{
    // Returns the texel at `at`, which must be in the image.
    #[Swag.Inline]
    mtd const load(at: S32x2)->F32x4 => Swag.Shader.load(Swag.Shader.image2D(0, 3, .index, Format), at)
}

impl Elements
{
    // Views a storage buffer descriptor as writable elements of `T`.
    //
    // The caller keeps the descriptor and its buffer alive while submitted work uses this view.
    // The descriptor range must contain the layout of `T`. This call checks the table kind and
    // presence of the descriptor without changing its ownership.
    func fromDescriptor(descriptor: Descriptor)->Elements!{T} fail
    {
        return {try storageDescriptorIndex(descriptor)}
    }

    // Returns the first of all the elements, for a function that takes them.
    #[Swag.Inline]
    mtd const items()->[*] T => Swag.Shader.buffer!{T}(0, 2, .index)

    // Returns the element at `at`, which must be in the buffer.
    #[Swag.Inline]
    mtd const opIndex(at: u32)->T => .items()[at]

    // Returns the place of the element at `at`, to change it.
    #[Swag.Inline]
    mtd const opIndexPtr(at: u32)->*T => .items() + at
}

impl ConstElements
{
    // Views a storage buffer descriptor as read-only elements of `T`.
    //
    // The same lifetime and layout requirements as [[Gpu.Canvas.Elements.fromDescriptor]] apply.
    func fromDescriptor(descriptor: Descriptor)->ConstElements!{T} fail
    {
        return {try storageDescriptorIndex(descriptor)}
    }

    // Returns the first of all the elements, for a function that takes them.
    #[Swag.Inline]
    mtd const items()->[*] const T => Swag.Shader.readBuffer!{T}(0, 2, .index)

    // Returns the element at `at`, which must be in the buffer.
    #[Swag.Inline]
    mtd const opIndex(at: u32)->T => .items()[at]

    // Returns the place of the element at `at`, to read a part of it.
    #[Swag.Inline]
    mtd const opIndexPtr(at: u32)->*const T => .items() + at
}


// Accepts a non-null entry of the buffer table.
private func storageDescriptorIndex(descriptor: Descriptor)->u32 fail
{
    if descriptor.kind != .Buffer or not descriptor.isValid()
    {
        fail Core.Errors.BadParameterError{"A typed buffer view needs a live storage buffer descriptor"}
    }

    return descriptor.index
}
