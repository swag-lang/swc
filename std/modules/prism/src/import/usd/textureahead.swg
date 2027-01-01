#global namespace Usd

using Core

// Decoded bytes read ahead that can wait for a material. Beyond, textures are decoded on demand.
private const MinWaitingBytes = 256_u64 * 1024 * 1024

// Encoded bytes on any machine, and images for each thread, that one batch decodes.
private const MinBatchBytes = 64_u64 * 1024 * 1024
private const BatchImages   = 4_u64

// Lets the importer read a file before it knows whether it needs it.
interface IReadAhead
{
    // Returns the bytes of the file `path` without counting them in the byte budget of the import.
    // Fails for every file that [[IAssetSource.read]] refuses.
    mtd readAhead(path: string)->Array!{u8} fail

    // Counts the `size` bytes of a file read ahead, now that it is used. Fails beyond the budget.
    mtd useAhead(size: u64) fail
}

// An image file, decoded.
struct DecodedTexture
{
    size:   u64                 // Encoded bytes.
    image:  Pixel.Image         // Without pixels when the file is damaged or over the limits.
    blocks: CompressedImage     // See [[SourceImage.blocks]].
}

// Decodes the textures of a stage before its materials ask for them, a batch in parallel.
//
// A material reads few textures, and whether it can use one decides what comes next, so what the
// materials to come will ask for is a guess: the image files that the prims name, in order. A wrong
// one costs time only. A texture read ahead changes neither the scene nor the budgets.
struct TexturesAhead
{
    private
    {
        paths:        Array!{String}                      // Image files the stage names.
        indices:      HashTable!{String, u32}             // Index in `paths` by path.
        isTried:      Array!{bool}                        // Whether each of them was in a batch.
        ready:        HashTable!{u32, DecodedTexture}     // Decoded textures nobody took yet.
        waitingBytes: u64
        isListed:     bool
    }
}

// Decodes the image file `path` whose content is `bytes`.
func decodeTexture(path: string, bytes: [..] const u8, options: ImportOptions)->DecodedTexture
{
    // A member of a package names its format by its own extension.
    var result: #returntype
    result.size = bytes.count
    let name   = Utf8.endsWith(path, "]") ? path[0 until path.count - 1] : path
    let limits = Pixel.DecodeOptions{maxInputBytes: options.maxInputBytes,
                                     maxPixels: options.maxImagePixels,
                                     maxDecodedBytes: options.maxImageBytes}
    result.image  = catch decodeTexels(name, bytes, limits) { return result }
    result.blocks = Gltf.blockImage(bytes, options.textureCompression, limits)
    return result
}

impl TexturesAhead
{
    // Takes the texture `path` in `output`, decoding it with the ones likely to follow. Returns false
    // when it has to be read on its own.
    mtd take(builder: *const SceneBuilder, path: string, output: *DecodedTexture)->bool
    {
        if Swag.workerCount() < 2
        {
            return false
        }

        if not .isListed
        {
            .isListed = true
            .list(builder.stage)
        }

        let index = .indices.tryFind(path)
        if not index
        {
            return false
        }

        let first = index.value
        if not .isTried[first] and .waitingBytes < Cook.hostTransferBudget(MinWaitingBytes)
        {
            if builder.source is IReadAhead as source
            {
                .decodeFrom(first, source, builder.options)
            }
        }

        let found = .ready.tryFind(first)
        if not found
        {
            return false
        }

        .waitingBytes -= found.value.image.pixels.count
        deref output  = #move found.value
        .ready.remove(first)
        return true
    }

    // Lists the image files that the prims of `stage` name, without those of the dome lights, which
    // read their own.
    private mtd list(stage: *const Layer)
    {
        for ref prim in stage.prims where not prim.typeName.startsWith("DomeLight")
        {
            for ref property in prim.properties where property.typeName == "asset"
            {
                let path = property.value.text()
                if not path.count or
                   Utf8.indexOf(path, "<UDIM>") != Swag.U64.Max or
                   .indices.contains(path)
                {
                    continue
                }

                switch Path.lowercaseExtension(path).toString()
                {
                case ".png", ".jpg", ".jpeg", ".exr", ".hdr", ".tga",
                     ".bmp", ".webp", ".tif", ".tiff", ".ktx2", ".dds":
                    break

                default: continue
                }

                .indices.add(path, cast(u32, .paths.count))
                .paths.add(path)
                .isTried.add(false)
            }
        }
    }

    // Decodes texture `first`, and those after it that fit a batch.
    private mtd decodeFrom(first: u32, source: IReadAhead, options: ImportOptions)
    {
        struct Job
        {
            path:   String
            index:  u32
            bytes:  Array!{u8}
            result: DecodedTexture
        }

        var jobs: Array!{Job}
        let limit = (cast(u64, Swag.workerCount()) + 1) * BatchImages
        let bytes = Math.max(MinBatchBytes, Cook.hostTransferBudget(MinWaitingBytes) / 4)
        var size  = 0_u64
        for index in first until cast(u32, .paths.count) where not .isTried[index]
        {
            if jobs.count == limit or size >= bytes or Swag.isCancelled()
            {
                break
            }

            // A file that cannot be read fails again when a material asks for it.
            .isTried[index] = true
            var job = Job{path: .paths[index], index: index}
            job.bytes = catch source.readAhead(job.path) { continue }
            size      += job.bytes.count
            jobs.add(#move job)
        }

        // Images differ too much in size for a loop cut in equal parts.
        var graph: Threading.TaskGraph
        let slots = jobs.toSlice()
        for index in slots.count
        {
            discard graph.add(func|slots, ref options, index|(_)
            {
                let job = ref slots[index]
                if not Swag.isCancelled()
                {
                    job.result = decodeTexture(job.path, job.bytes.toSlice(), options)
                }

                job.bytes.free()
            })
        }

        catch graph.run()
        {
            return
        }
        if Swag.isCancelled()
        {
            return
        }

        for ref job in jobs
        {
            .waitingBytes += job.result.image.pixels.count
            .ready.add(job.index, #move job.result)
        }
    }
}
