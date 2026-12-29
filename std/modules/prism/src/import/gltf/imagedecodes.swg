#global namespace Gltf

using Core

// What the images, morph targets and keyframes of one import hold, in bytes. A document that names
// the same bytes many times would otherwise multiply them without bound.
struct CopyTotal
{
    used: u64     // Charged by the importing thread and by the image jobs.
}

impl CopyTotal
{
    // Adds `count` bytes. Returns false once the total exceeds `limit`.
    mtd charge(count, limit: u64)->bool
    {
        let before = Atomic.add(ref .used, count)
        return count <= limit and before <= limit - count
    }
}

// An image whose source another image already decodes.
struct ImageAlias
{
    index:  u64     // Index of the image in the document.
    source: u32     // Index of the image that decodes the same source.
}

// Reads and decodes the images of a document as jobs of a [[Core.Threading.TaskGraph]], one job
// per image.
//
// Images are independent and decoding them is most of the import of a textured scene, so the
// importer starts the jobs as soon as it knows where every image is, imports materials and
// meshes meanwhile, and joins them before it returns the scene. A job reads the file of an
// external image itself and releases the encoded bytes once decoded. Each job writes only its
// own slots. Jobs start in decreasing order of encoded size, so the largest
// images do not end the import alone on one worker. When the import fails or is cancelled
// before it joins them, the jobs that have not started are skipped.
#[Swag.NoCopy]
struct ImageDecodes
{
    images:      Array!{Pixel.Image}         // Decoded image of each document image; empty when skipped.
    compressed:  Array!{CompressedImage}     // Authored GPU blocks or decoded mip tails, when retained.
    failures:    Array!{String}              // Why each image could not be read or decoded; empty when it was.
    files:       Array!{String}              // File holding each encoded image; empty when its bytes are in memory.
    sources:     Array!{ImageSource}         // Images to decode, in the order their jobs start.
    aliases:     Array!{ImageAlias}          // Images copied from another once the jobs are done.
    total:       CopyTotal                   // Shared with the morph targets and keyframes of the import.
    byteLimit:   u64                         // Limit of `total` for the jobs.
    isOverLimit: u32                         // Set by a job that found the total over its limit.
    options:     Pixel.DecodeOptions
    compression: TextureCompression     // GPU block format images decoded by [[Pixel.Image.decode]] also keep.
    graph:       Threading.TaskGraph
}

// One image to read and decode.
struct ImageSource
{
    index:    u64                     // Index of the image in the document.
    uri:      string                  // URI the document gives, for failure messages.
    bytes:    [..] const u8 = ""      // Encoded image, when it is not read from a file.
    size:     u64                     // Encoded size: of `bytes`, or of the file when the import started.
    decoder:  maybe IImageDecoder     // Registered decoder, or null for [[Pixel.Image.decode]].
    mimeType: string                  // Type the document declares, for a registered decoder.
}

impl ImageDecodes
{
    // Skips the jobs that have not started, then waits for the others, so none outlives the
    // slots it writes. After `finish`, every job has run already.
    mtd opDrop()
    {
        .graph.cancel()
        .graph.wait()
    }

    // Prepares `count` image slots, decoded with `options`, and kept as GPU blocks in
    // `compression` when their file holds such blocks.
    mtd setup(count: u64, options: Pixel.DecodeOptions, compression: TextureCompression)
    {
        .options     = options
        .compression = compression
        .images.resize(count)
        .compressed.resize(count)
        .failures.resize(count)
        .files.resize(count)
    }

    // Records that image `index` is decoded from `bytes`, or from the `fileSize` bytes of `file`
    // when it is not empty, by `decoder` when it is not null.
    mtd assign(index: u64, uri: string, bytes: [..] const u8, file: String, fileSize: u64, decoder: maybe IImageDecoder, mimeType: string)
        where ends .sources
    {
        let size = file.isEmpty() ? bytes.count : fileSize
        .files[index] = file
        .sources.add(ImageSource{index, uri, bytes, size, decoder, mimeType})
    }

    // Starts one job for every assigned image, largest first, and returns at once.
    mtd start()
        where ends .graph
    {
        .sources.sort(func(x, y: ImageSource)->s32 => x.size != y.size ? y.size <=> x.size : x.index <=> y.index)
        let context = me
        for i in .sources.count
        {
            let source = ref .sources[i]
            discard .graph.add(func|context, source|(_) { context.decode(source) })
        }

        .graph.start()
    }

    // Waits for the jobs, then moves the decoded images out and their GPU blocks into
    // `compressed`. Fails with the failure of the image with the lowest index, whatever order the
    // jobs ran in.
    mtd finish(compressed: *Array!{CompressedImage})->Array!{Pixel.Image} fail
        where compressed keeps me
    {
        try .graph.join()
        if .isOverLimit != 0
        {
            fail copyLimitError(.byteLimit)
        }

        for failure in .failures where not failure.isEmpty()
        {
            fail invalidError("%", failure)
        }

        for copy in .aliases
        {
            if not .total.charge(.imageBytes(copy.source), .byteLimit)
            {
                fail copyLimitError(.byteLimit)
            }

            .images[copy.index]     = .images[copy.source]
            .compressed[copy.index] = .compressed[copy.source]
        }

        deref compressed = #move .compressed
        return #move .images
    }

    // Returns the bytes that image `index` holds once decoded.
    mtd const imageBytes(index: u64)->u64 => .images[index].pixels.count + .compressed[index].blocks.count

    // Reads and decodes `source` into its slot, or records why it cannot.
    mtd decode(source: *const ImageSource)
    {
        // Nothing more is built for an import that fails anyway.
        if Atomic.get(ref .total.used) > .byteLimit
        {
            return
        }

        var bytes = source.bytes
        var owned: Array!{u8}
        let file  = ref .files[source.index]
        if not file.isEmpty()
        {
            owned = catch File.readAllBytes(deref file, source.size) as e
            {
                .failures[source.index] = Format.toString("glTF image % cannot read \"%\": %", source.index, source.uri, Errors.message(e))
                return
            }

            bytes = owned.toSlice()
        }

        var failure: Swag.Error
        catch
        {
            if let decoder = source.decoder
            {
                .images[source.index] = try decoder.decodeImage(bytes, source.mimeType, .options)
            }
            else
            {
                .images[source.index] = try decodeTexels("", bytes, .options)
                let mips = texelMipTail(bytes, .options)
                .compressed[source.index] = mips.levels ? #move mips : blockImage(bytes, .compression, .options)
            }
        } into failure
        if not failure.isEmpty()
        {
            .failures[source.index] = Format.toString("glTF image % cannot be decoded: %", source.index, Errors.message(failure.value()))
        }
        else if not .total.charge(.imageBytes(source.index), .byteLimit)
        {
            .images[source.index]     = {}
            .compressed[source.index] = {}
            Atomic.set(ref .isOverLimit, 1_u32)
        }
    }
}
