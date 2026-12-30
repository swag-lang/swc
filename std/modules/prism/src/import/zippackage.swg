#global #[Swag.StrictSafety]
#global internal

using Core

// Parts in one package. Each costs an index entry far larger than its directory record.
private const MaxParts = 65536_u64

private func zipLimitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

private func zipInvalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

// Reports a failure of the ZIP reader as an import failure that names what was read.
private func raisePackageFailure(failure: *const Swag.Error, subject: string) fail
{
    if failure.value() is Compress.Zip.ZipError as zip
    {
        if zip.fault == .TooManyEntries
        {
            fail zipLimitError("ZIP package exceeds the limit of % parts", MaxParts)
        }

        let message = Errors.mkString(Format.toString("%: %", subject, zip.message))
        if zip.isUnsupported()
        {
            fail Errors.UnsupportedFormatError{message}
        }

        fail Errors.InvalidFormatError{message}
    }

    if failure.value() is Errors.InvalidFormatError
    {
        fail zipInvalidError("% cannot be unpacked: %", subject, Errors.message(failure.value()))
    }

    try failure.raise()
}

// Reads the parts of a ZIP package held in memory, such as an Open Packaging Conventions document.
//
// Opening reads the central directory only. A part is unpacked on demand by
// [[Prism.ZipPackage.read]], and nothing is ever written to disk, so a part name cannot
// reach a file outside the package. Part names are compared without ASCII case, as the packaging
// conventions require, and two parts of the same name are refused.
//
// The package borrows the bytes it was opened from.
struct ZipPackage
{
    private
    {
        bytes:  [..] const u8 = ""
        reader: Compress.Zip.Reader
        names:  HashTable!{String, u32}     // Index of each file part by its key.
    }
}

func partKey(name: string)->String
{
    var result = String.from(name)
    result.makeLower(.Latin1)
    return result
}

impl ZipPackage
{
    // Reads the directory of the package held in `bytes`, which must outlive the result.
    //
    // Accepts ZIP64 packages, and those written as a stream, whose sizes follow the data. Fails
    // when the directory is malformed, spans several disks, names a part twice or lists more
    // than 65536 parts.
    func open(bytes: [..] const u8)->ZipPackage fail
    {
        var result: #returntype
        result.bytes = bytes
        var failure: Swag.Error
        catch
        {
            result.reader = #move try Compress.Zip.Reader.openMemory(bytes, maxEntries: MaxParts)
        } into failure

        try raisePackageFailure(ref failure, "ZIP package")
        for index in result.reader.entries.count
        {
            // A name ending with a slash only records a directory.
            let name = result.partName(index)
            if name.count == 0 or name[name.count - 1] == '/'
            {
                continue
            }

            let key = partKey(name)
            if result.names.contains(key)
            {
                fail zipInvalidError("ZIP package names the part \"%\" twice", name)
            }

            result.names.add(key, cast(u32, index))
        }

        return result
    }

    // Returns the name of the part `name` as the package writes it, or an empty string without such
    // a part.
    mtd const nameOf(name: string)->string
    {
        let found = .names.tryFind(partKey(name))
        return found ? .partName(found.value) : ""
    }

    // Returns the name of the first part whose extension is `extension`, or an empty string.
    mtd const firstWithExtension(extension: string)->string
    {
        for index in .reader.entries.count
        {
            let name = .partName(index)
            if name.count and
               name[name.count - 1] != '/' and
               Path.lowercaseExtension(name) == extension
            {
                return name
            }
        }

        return ""
    }

    // Unpacks the part `name`, and takes its size from `budget`.
    //
    // Fails when the part is absent, encrypted, compressed by another method than Deflate,
    // larger than `budget`, or when its records or its data do not match the directory.
    // The declared size bounds the memory used.
    mtd const read(name: string, budget: *u64)->Array!{u8} fail
    {
        let found = .names.tryFind(partKey(name))
        if not found
        {
            fail zipInvalidError("ZIP package has no part \"%\"", name)
        }

        let entry = ref .reader.entries[found.value]
        if entry.uncompressedSize > deref budget
        {
            fail zipLimitError("ZIP part \"%\" unpacks to % and exceeds the % left to read", name, Format.byteSize(entry.uncompressedSize), Format.byteSize(deref budget))
        }

        var result:  #returntype
        var failure: Swag.Error
        catch
        {
            let input = Compress.Zip.memoryReadAt(.bytes)
            try Compress.Zip.checkSupported(entry)
            let offset = try Compress.Zip.payloadOffset(input, .bytes.count, entry)
            result = #move try Compress.Zip.unpack(input, entry, offset)
        } into failure

        try raisePackageFailure(ref failure, Format.toString("ZIP part \"%\"", name).toString())
        deref budget -= entry.uncompressedSize
        return result
    }

    // The name of an entry as stored, borrowed from the package bytes.
    private mtd const partName(index: u64)->string => cast(string, .reader.entries[index].name)
}
