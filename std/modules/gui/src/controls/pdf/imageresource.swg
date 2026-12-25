#global internal
#global namespace Pdf

using Core, Pixel, Core.Directory, Gui.Properties

enum EncodedImageFilter
{
    Dct
    Flate
    Ccitt
    Jpx
    Jbig2
}

struct EncodedFaxParameters
{
    k:           s64
    rows:        s64
    damagedRows: s64
    blackIs1:    bool
    byteAlign:   bool
    endOfLine:   bool
    endOfBlock:  bool = true
}

struct SoftMaskMatte
{
    values:   [3] f64
    channels: u8
}

// Owns the source stream of an independently stored grayscale soft mask.
struct EncodedSoftMask
{
    bytes:              Array!{u8}
    intent:             String
    imageIntent:        String
    width:              s32
    height:             s32
    filter:             EncodedImageFilter
    bits:               u8 = 8
    predictor:          u8 = 1
    matte:              SoftMaskMatte
    inverted:           bool
    decodePresent:      bool
    interpolate:        bool
    interpolatePresent: bool
}

struct EncodedImageStream
{
    bytes:              Array!{u8}
    palette:            Array!{u8}
    colorKey:           Array!{s64}     // Bounds of the original JPEG /Mask array.
    paletteChannels:    u8
    filter:             EncodedImageFilter
    channels:           u8
    bits:               u8 = 8
    predictor:          u8 = 1
    invertedSamples:    u8      // Component bits whose stored samples use [1 0].
    stencilTint:        u32     // Opaque stencil tint in ARGB, with zero used by other images.
    interpolate:        bool
    jpegColorTransform: s8 = -1     // An explicit DCT ColorTransform value, or -1 when omitted.
    decodePresent:      bool
    interpolatePresent: bool
    private softMasks:  Array!{EncodedSoftMask}     // Holds a descriptor only when a source mask was retained.
    fax:                EncodedFaxParameters
    decodeBounds:       Array!{f64}     // Exact noncanonical JPEG /Decode bounds.
}

impl EncodedImageStream
{
    mtd retainMask(mask: #move EncodedSoftMask)
        where ends .softMasks
    {
        .softMasks.clear()
        .softMasks.add(#move mask)
    }

    mtd const softMask()->maybe *const EncodedSoftMask => .softMasks.count ? .softMasks.storage() : null

    mtd const byteCount()->u64
    {
        let mask = .softMask()
        return .bytes.count + .palette.count + .colorKey.count * #sizeof(s64) + .decodeBounds.count * #sizeof(f64) +
               (mask ? mask.bytes.count + mask.intent.count + mask.imageIntent.count : 0)
    }
}

private struct ImageResource
{
    pointMagnification: bool
    stencil: bool
    image:   Image
    encoded: EncodedImageStream
}

// A decoded page and the reader cache each own their references to read-only pixels.
struct ImageReference
{
    private resource: Shared!{ImageResource}
}

impl ImageReference
{
    func create(image: #move Image)->ImageReference
    {
        var encoded: EncodedImageStream
        return create(#move image, #move encoded)
    }

    func create(image: #move Image, encoded: #move EncodedImageStream, pointMagnification = false, stencil = false)->ImageReference
    {
        return {Shared!{ImageResource}.create({pointMagnification, stencil, #move image, #move encoded})}
    }

    mtd const value()->maybe *const Image
    {
        let resource = .resource.get()
        return resource ? ref resource.image : null
    }

    mtd const encoded()->*const EncodedImageStream => ref .resource.get()!.encoded

    mtd const permitsPointMagnification()->bool
    {
        let resource = .resource.get()
        return resource and resource.pointMagnification
    }

    // Tells whether the image is a stencil mask, whose coverage is replicated whenever it grows.
    mtd const isStencil()->bool
    {
        let resource = .resource.get()
        return resource and resource.stencil
    }

    // Applying a page-specific mask edits a private image.
    mtd edit()->*Image
    {
        if .resource.ownerCount() != 1
        {
            var pixels = .resource.get()!.image
            deref me = #move create(#move pixels)
        }

        let resource = unwrap .resource.getMutable()
        resource.encoded = {}
        resource.pointMagnification = false
        resource.stencil = false
        return ref resource.image
    }
}
