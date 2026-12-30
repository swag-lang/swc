#global namespace Compress.Zip
#global public
#global #[Swag.StrictSafety]

// Why a ZIP archive or one of its entries cannot be read.
enum Fault
{
    ShortField16            // A record ends before a 16-bit field.
    ShortField32            // A record ends before a 32-bit field.
    ExtraField              // An extra field extends past its record.
    TooShort                // The file cannot hold an end record.
    EndMissing              // No end record closes the file.
    MultiDisk               // The archive spans several disks.
    Zip64Locator            // The ZIP64 end locator is missing.
    Zip64MultiDisk          // The ZIP64 records name several disks.
    Zip64EndOutside         // The ZIP64 end record lies outside the file.
    Zip64EndSignature       // The ZIP64 end record has another signature.
    Zip64Uncompressed       // The ZIP64 uncompressed size is missing.
    Zip64Compressed         // The ZIP64 compressed size is missing.
    Zip64Offset             // The ZIP64 local header offset is missing.
    Zip64Disk               // The ZIP64 disk number is missing.
    DirectoryOutside        // The central directory lies outside the file.
    DirectoryTruncated      // The central directory ends inside a record.
    EntrySignature          // A directory record has another signature.
    EntryOverflow           // A directory record extends past the directory.
    MultiDiskEntry          // An entry starts on another disk.
    TooManyEntries          // The directory lists more entries than the caller accepts.
    Encrypted               // The entry is encrypted.
    Method                  // The entry uses a compression method that is not supported.
    TooLarge                // The entry exceeds the size the caller accepts.
    LocalOutside            // The local header lies outside the archive.
    LocalTruncated          // The local header is truncated.
    LocalSignature          // The local header has another signature.
    LocalMethodFlags        // The local method or flags differ from the directory.
    LocalName               // The local name differs from the directory.
    LocalCrc                // The local checksum differs from the directory.
    LocalSizes              // The local sizes differ from the directory.
    LocalZip64Sizes         // The local ZIP64 sizes are missing.
    LocalFields             // The local name and extra field lie outside the archive.
    PayloadOutside          // The payload lies outside the archive.
    PayloadTruncated        // The payload cannot be read whole.
    DescriptorTruncated     // The data descriptor is missing or truncated.
    DescriptorMismatch      // The data descriptor differs from the directory.
    PackedSize              // The Deflate stream does not end where the directory says.
    SizeMismatch            // The entry expands to another size than declared.
    Checksum                // The decoded bytes do not match their checksum.
}

// The failure of the ZIP readers.
//
// `fault` lets a consumer report the cause in its own words, or in another language.
struct ZipError
{
    public
    {
        using base: Swag.BaseError     // Error state.
        fault:      Fault     // Cause of the failure.
        method:     u16       // Compression method of the entry, for [[Core.Compress.Zip.Fault.Method]].
    }
}

impl ZipError
{
    // Whether the archive is well formed but uses a feature these readers do not handle.
    mtd const isUnsupported()->bool =>
        .fault == .MultiDisk or
        .fault == .Zip64MultiDisk or
        .fault == .MultiDiskEntry or
        .fault == .Encrypted or
        .fault == .Method

    // Builds the error of `fault` with its default message.
    func from(fault: Fault, method: u16 = 0)->ZipError
    {
        var result = ZipError{{faultMessage(fault)}, fault, method}
        if fault == .Method
        {
            result.message = Errors.mkString(Format.toString("ZIP compression method % is not supported", method))
        }

        return result
    }
}

private func faultMessage(fault: Fault)->string
{
    switch fault
    {
    case .ShortField16:        return "ZIP record ends before a 16-bit field"
    case .ShortField32:        return "ZIP record ends before a 32-bit field"
    case .ExtraField:          return "ZIP extra field extends past its directory entry"
    case .TooShort:            return "file is too short to contain a ZIP end record"
    case .EndMissing:          return "ZIP end record is missing"
    case .MultiDisk:           return "multi-disk ZIP archives are not supported"
    case .Zip64Locator:        return "ZIP64 end locator is missing"
    case .Zip64MultiDisk:      return "multi-disk ZIP64 archives are not supported"
    case .Zip64EndOutside:     return "ZIP64 end record lies outside the file"
    case .Zip64EndSignature:   return "ZIP64 end record has the wrong signature"
    case .Zip64Uncompressed:   return "ZIP64 entry is missing its uncompressed size"
    case .Zip64Compressed:     return "ZIP64 entry is missing its compressed size"
    case .Zip64Offset:         return "ZIP64 entry is missing its local-header offset"
    case .Zip64Disk:           return "ZIP64 entry is missing its disk number"
    case .DirectoryOutside:    return "ZIP central directory lies outside the file"
    case .DirectoryTruncated:  return "ZIP central directory ends inside an entry"
    case .EntrySignature:      return "ZIP central-directory entry has the wrong signature"
    case .EntryOverflow:       return "ZIP central-directory entry extends past the directory"
    case .MultiDiskEntry:      return "multi-disk ZIP entries are not supported"
    case .TooManyEntries:      return "ZIP archive contains too many entries"
    case .Encrypted:           return "encrypted ZIP entries are not supported"
    case .Method:              return "ZIP compression method is not supported"
    case .TooLarge:            return "ZIP entry is too large"
    case .LocalOutside:        return "ZIP local header lies outside the file"
    case .LocalTruncated:      return "ZIP local header is truncated"
    case .LocalSignature:      return "ZIP local header has the wrong signature"
    case .LocalMethodFlags:    return "ZIP compression method or flags differ from the directory"
    case .LocalName:           return "ZIP file name differs from the directory"
    case .LocalCrc:            return "ZIP local header checksum differs from the directory"
    case .LocalSizes:          return "ZIP local header sizes differ from the directory"
    case .LocalZip64Sizes:     return "ZIP64 local header is missing its size fields"
    case .LocalFields:         return "ZIP local header fields lie outside the file"
    case .PayloadOutside:      return "ZIP entry payload lies outside the file"
    case .PayloadTruncated:    return "ZIP entry payload is truncated"
    case .DescriptorTruncated: return "ZIP data descriptor is missing or truncated"
    case .DescriptorMismatch:  return "ZIP data descriptor checksum or sizes differ from the directory"
    case .PackedSize:          return "ZIP entry compressed size differs from its Deflate stream"
    case .SizeMismatch:        return "ZIP entry expands to a different size than its directory declares"
    case .Checksum:            return "ZIP entry checksum does not match its directory"
    }
}
