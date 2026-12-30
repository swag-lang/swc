#global #[Swag.StrictSafety]

//! Writes TIFF files that hold several pages.
//
#global namespace Tiff

using Core, Core.Errors

// Writes a TIFF file with one page per image.
//
// Pages can differ in size, format and compression. Each one is written as it is added, so only one
// page is held in memory, and the file is a valid TIFF after every page. Call
// [[Pixel.Tiff.PageWriter.end]] after the last page to close the file.
//
// ```swag
// using Pixel
//
// var writer = try Tiff.PageWriter.create("scans.tiff", {compression: .Deflate})
// for image in scans
// {
//     try writer.addPage(image)
// }
//
// try writer.end()
// ```
#[Swag.Opaque, Swag.NoCopy]
public struct PageWriter
{
    private
    {
        sink:    ByteSink
        options: EncodeOptions
        link:    u64     // File offset of the field that locates the next page.
        pages:   u32
        isOpen:  bool
    }
}

public impl PageWriter
{
    // Creates or replaces `fileName`. `options` is the default compression of its pages.
    func create(fileName: string, options: EncodeOptions = {})->PageWriter fail
        where result from nothing
    {
        const FirstLink = 4_u64
        var result: #returntype
        var header: ConcatBuffer
        writeHeader(ref header, 0)
        result.sink    = try ByteSink.createFile(fileName)
        result.options = options
        result.link    = FirstLink
        result.isOpen  = true
        try result.sink.write(unwrap header.toSlice())
        return result
    }

    // Adds a page with the default compression of the file.
    mtd addPage(image: Image, name: string = "") fail
        where ends me
        where ends .sink.buffer
    {
        try .addPage(image, name, .options)
    }

    // Adds a page, with an optional name that readers can list.
    //
    // Premultiplied images are converted to straight alpha. An invalid image, or a page that would
    // take the file past 4 GB, fails before anything is written and leaves the previous pages intact.
    mtd addPage(image: Image, name: string, options: EncodeOptions) fail
        where ends me
        where ends .sink.buffer
    {
        if not .isOpen
        {
            fail BadParameterError{"TIFF page writer is closed"}
        }

        if image.isValid() and image.alphaMode == .Premultiplied
        {
            let straight = image.convertedAlphaTo(.Straight)
            try .writePage(straight, name, options)
        }
        else
        {
            try .writePage(image, name, options)
        }
    }

    // Closes the file. At least one page is required, and later calls do nothing.
    mtd end() fail
        where ends me
        where ends .sink.buffer
    {
        if not .isOpen
        {
            return
        }

        if not .pages
        {
            fail InvalidFormatError{"TIFF file needs at least one page"}
        }

        try .sink.close()
        .isOpen = false
    }
}

private impl PageWriter
{
    mtd writePage(image: Image, name: string, options: EncodeOptions) fail
        where ends me
        where ends .sink.buffer
    {
        var page = try compressPage(image, options)
        page.name   = name
        page.paged  = true
        page.number = .pages

        // Directories and strips start at even offsets.
        let end   = .sink.position()
        let start = end + (end & 1)
        var bytes: ConcatBuffer
        if end & 1
        {
            bytes.addNative(0_u8)
        }

        let link = try page.write(ref bytes, image, start)
        for bucket in bytes where bucket.count
        {
            try .sink.write(bucket.bytes())
        }

        // The previous page gives access to this one only once it is complete.
        let directory = [Math.nativeToLittleEndian(cast(u32, page.directoryOffset(start)))]
        try .sink.patch(.link, Slice.asBytes(directory))
        .link  = link
        .pages += 1
    }
}
