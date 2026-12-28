//! Format: HEIF still image item container (ISO/IEC 23008-12).
//! Supported: HEVC image items, grids, and identity-derived images.
//! Role: Resolves bounded image item locations, properties, and grid references.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Audio

#[Swag.ConstExpr]
func boxType(name: string)->u32 => Mp4.fourCc(cast(u32, name[0]), cast(u32, name[1]), cast(u32, name[2]), cast(u32, name[3]))

const FileTypeId               = boxType("ftyp")
const MetadataId               = boxType("meta")
const PrimaryItemId            = boxType("pitm")
const ItemInfoId               = boxType("iinf")
const ItemEntryId              = boxType("infe")
const LocationId               = boxType("iloc")
const ReferenceId              = boxType("iref")
const DataId                   = boxType("idat")
const PropertiesId             = boxType("iprp")
const PropertyIdsId            = boxType("ipco")
const AssociationsId           = boxType("ipma")
const ExtentsId                = boxType("ispe")
const ConfigId                 = boxType("hvcC")
const JpegConfigId             = boxType("jpgC")
const Av1ConfigId              = boxType("av1C")
const Jpeg2000ConfigId         = boxType("j2kH")
const UncompressedConfigId     = boxType("uncC")
const ComponentDefinitionId    = boxType("cmpd")
const ItemCompressionId        = boxType("cmpC")
const CompressedExtentId       = boxType("icef")
const LegacyCompressedRangesId = boxType("icbr")
const ApertureId               = boxType("clap")
const RotationId               = boxType("irot")
const MirrorId                 = boxType("imir")
const ColorId                  = boxType("colr")
const PixelInfoId              = boxType("pixi")
const PixelAspectId            = boxType("pasp")
const GridId                   = boxType("grid")
const OverlayId                = boxType("iovl")
const IdentityId               = boxType("iden")
const DerivedImageId           = boxType("dimg")
const AuxiliaryId              = boxType("auxl")
const PremultipliedId          = boxType("prem")
const ThumbnailId              = boxType("thmb")
const DescriptionId            = boxType("cdsc")
const ExifItemId               = boxType("Exif")
const AuxTypeId                = boxType("auxC")
const Hvc1Id                   = boxType("hvc1")
const Hev1Id                   = boxType("hev1")
const Av1Id                    = boxType("av01")
const JpegId                   = boxType("jpeg")
const Jpeg2000Id               = boxType("j2k1")
const UncompressedId           = boxType("unci")

const MaxItems        = 4096_u32
const MaxReferences   = 4096_u32
const MaxProperties   = 32767_u32
const NclxId          = boxType("nclx")
const IccRestrictedId = boxType("rICC")
const IccProfileId    = boxType("prof")

struct Extent
{
    offset: u64
    size:   u64
}

struct Item
{
    kind:          u32
    protection:    u16
    dataReference: u16
    construction:  u16
    hasLocation:   bool
    extents:       Array!{Extent}
    associations:  Array!{u16}     // The high bit denotes an essential property.
    sources:       Array!{u32}     // Source image IDs in the order of the derived image reference.
}

struct ItemReference
{
    from:   u32
    target: u32
}

struct Container
{
    bytes:         [..] const u8
    primary:       u32
    itemData:      Mp4.Box
    items:         HashTable!{u32, Item}
    properties:    Array!{Mp4.Box}
    auxiliary:     Array!{ItemReference}
    premultiplied: Array!{ItemReference}
    thumbnails:    Array!{ItemReference}
    descriptions:  Array!{ItemReference}
}

private func isImageBrand(kind: u32)->bool => kind == boxType("mif1") or
                                              kind == boxType("heic") or
                                              kind == boxType("heix") or
                                              kind == boxType("hevc") or
                                              kind == boxType("hevx") or
                                              kind == boxType("unif") or
                                              kind == boxType("j2ki") or
                                              kind == boxType("avif") or
                                              isSequenceBrand(kind)

private func isSequenceBrand(kind: u32)->bool => kind == boxType("msf1") or
                                                 kind == boxType("hevc") or
                                                 kind == boxType("hevx") or
                                                 kind == boxType("avis") or
                                                 kind == boxType("avio")

private const ImageSignatureByteLimit = 256_u64

private func readBrand(bytes: [..] const u8, offset: u64)->u32 =>
    (cast(u32, bytes[offset]) << 24) |
    (cast(u32, bytes[offset + 1]) << 16) |
    (cast(u32, bytes[offset + 2]) << 8) |
    cast(u32, bytes[offset + 3])

// Matches a brand in the bounded file-type header without opening the container.
func hasFileTypeBrand(bytes: [..] const u8, brand: u32)->bool
{
    if bytes.count < 16 or readBrand(bytes, 4) != FileTypeId
    {
        return false
    }

    var boxSize    = cast(u64, readBrand(bytes, 0))
    var brandStart = 8_u64
    if boxSize == 1
    {
        if bytes.count < 24
        {
            return false
        }

        boxSize = 0
        for index in 8
        {
            boxSize = (boxSize << 8) | bytes[8 + index]
        }

        brandStart = 16
    }
    else if not boxSize
    {
        boxSize = bytes.count
    }

    if boxSize < brandStart + 8 or (boxSize - brandStart) % 4 != 0
    {
        return false
    }

    let scanEnd = Math.min(Math.min(boxSize, bytes.count), ImageSignatureByteLimit)
    if brandStart + 4 <= scanEnd and readBrand(bytes, brandStart) == brand
    {
        return true
    }

    var offset = brandStart + 8     // Skip the major brand's minor-version word.
    while offset + 4 <= scanEnd
    {
        if readBrand(bytes, offset) == brand
        {
            return true
        }

        offset += 4
    }

    return false
}

func hasAvifBrand(bytes: [..] const u8)->bool => hasFileTypeBrand(bytes, boxType("avif")) or
                                                 hasFileTypeBrand(bytes, boxType("avis")) or
                                                 hasFileTypeBrand(bytes, boxType("avio"))

private func hasCompleteFileTypeHeader(bytes: [..] const u8)->bool
{
    if bytes.count < 16 or readBrand(bytes, 4) != FileTypeId
    {
        return false
    }

    var boxSize    = cast(u64, readBrand(bytes, 0))
    var brandStart = 8_u64
    if boxSize == 1
    {
        if bytes.count < 24
        {
            return false
        }

        boxSize = 0
        for index in 8
        {
            boxSize = (boxSize << 8) | bytes[8 + index]
        }

        brandStart = 16
    }
    else if not boxSize
    {
        boxSize = bytes.count
    }

    return boxSize >= brandStart + 8 and
           (boxSize - brandStart) % 4 == 0 and
           boxSize <= ImageSignatureByteLimit and
           boxSize <= bytes.count
}

func hasHeifBrand(bytes: [..] const u8)->bool
{
    if hasAvifBrand(bytes)
    {
        return false
    }

    const SpecificBrands = [boxType("heic"), boxType("heix"), boxType("hevc"),
                            boxType("hevx"), boxType("unif"), boxType("j2ki")]
    for brand in SpecificBrands
    {
        if hasFileTypeBrand(bytes, brand)
        {
            return true
        }
    }

    return hasCompleteFileTypeHeader(bytes) and
           (hasFileTypeBrand(bytes, boxType("mif1")) or hasFileTypeBrand(bytes, boxType("msf1")))
}

func openContainer(bytes: [..] const u8, allowSequence = false)->Container fail
{
    var result = Container{bytes: bytes}
    var source = ByteSource.openMemory(bytes)
    var meta: Mp4.Box
    var matchesBrand, sequence, movie: bool
    while source.position() < bytes.count
    {
        let box = try Mp4.readBox(ref source, bytes.count)
        switch box.kind
        {
        case FileTypeId:
            var reader = result.reader(box)
            let major  = try reader.readBigEndian!{u32}()
            matchesBrand = isImageBrand(major)
            sequence     = allowSequence and isSequenceBrand(major)
            discard try reader.readBigEndian!{u32}()     // The minor version is not a brand.
            while reader.remainingBytes().count
            {
                let brand = try reader.readBigEndian!{u32}()
                matchesBrand = matchesBrand or isImageBrand(brand)
                sequence     = sequence or (allowSequence and isSequenceBrand(brand))
            }

        case Mp4.MovieId:
            movie = true

        case MetadataId:
            if meta.kind
            {
                fail InvalidFormatError{"HEIF contains multiple metadata boxes"}
            }

            meta = box
        }

        try source.seek(box.end)
    }

    if not matchesBrand
    {
        fail UnsupportedFormatError{"file has no supported HEIF brand"}
    }

    let pictureTrack = sequence and movie
    if meta.kind
    {
        try result.readMetadata(meta, requirePrimary: not pictureTrack)
    }
    else if not pictureTrack
    {
        fail InvalidFormatError{"HEIF has no image metadata"}
    }

    return #move result
}

impl Container
{
    mtd const reader(box: Mp4.Box)->ByteStream => ByteStream.openRead(.bytes[box.data until box.end])

    mtd const boxSource(box: Mp4.Box, skip: u64)->ByteSource fail
    {
        if skip > box.end - box.data
        {
            fail InvalidFormatError{"HEIF box is shorter than its header fields"}
        }

        var source = ByteSource.openMemory(.bytes)
        try source.seek(box.data + skip)
        return #move source
    }

    mtd const requireItem(id: u32)->*const Item fail
    {
        let entry = .items.tryFind(id)
        if not entry or
           not entry.value.kind or
           (not entry.value.hasLocation and entry.value.kind != IdentityId)
        {
            fail InvalidFormatError{"HEIF refers to an incomplete image item"}
        }

        if entry.value.protection or entry.value.dataReference or entry.value.construction > 1
        {
            fail UnsupportedFormatError{"HEIF uses an unsupported image item storage method"}
        }

        return ref entry.value
    }

    private mtd ensureItem(id: u32)->*Item fail
    {
        if not id
        {
            fail InvalidFormatError{"HEIF image item identifier is zero"}
        }

        if .items.count >= MaxItems
        {
            let entry = .items.tryFind(id)
            if not entry
            {
                fail UnsupportedFormatError{"HEIF exceeds the image item limit"}
            }

            return ref entry.value
        }

        return ref .items.findOrAdd(id).value
    }

    private mtd readMetadata(meta: Mp4.Box, requirePrimary: bool) fail
    {
        var reader = .reader(meta)
        if try reader.readBigEndian!{u32}() != 0
        {
            fail UnsupportedFormatError{"HEIF metadata uses an unknown version"}
        }

        var source = try .boxSource(meta, 4)
        var hasReferences: bool
        while source.position() < meta.end
        {
            let box = try Mp4.readBox(ref source, meta.end)
            switch box.kind
            {
            case PrimaryItemId:
                try .readPrimaryItem(box)

            case ItemInfoId:
                try .readItemInfo(box)

            case LocationId:
                try .readLocations(box)

            case ReferenceId:
                if hasReferences
                {
                    fail InvalidFormatError{"HEIF contains multiple item reference boxes"}
                }

                try .readReferences(box)
                hasReferences = true

            case PropertiesId:
                try .readProperties(box)

            case DataId:
                if .itemData.kind
                {
                    fail InvalidFormatError{"HEIF contains multiple item data boxes"}
                }

                .itemData = box
            }

            try source.seek(box.end)
        }

        if requirePrimary and not .primary
        {
            fail InvalidFormatError{"HEIF has no primary image item"}
        }
    }

    private mtd readPrimaryItem(box: Mp4.Box) fail
    {
        var stream  = .reader(box)
        let version = try readVersion(ref stream, 1)
        if .primary
        {
            fail InvalidFormatError{"HEIF contains multiple primary image items"}
        }

        .primary = try readItemId(ref stream, version != 0)
        if not .primary
        {
            fail InvalidFormatError{"HEIF primary image item identifier is zero"}
        }
    }

    private mtd readItemInfo(box: Mp4.Box) fail
    {
        var stream  = .reader(box)
        let version = try readVersion(ref stream, 2)
        let count   = try readItemId(ref stream, version != 0)
        if count > MaxItems
        {
            fail UnsupportedFormatError{"HEIF exceeds the image item limit"}
        }

        var source = try .boxSource(box, version == 0 ? 6 : 8)
        for _ in count
        {
            let entry = try Mp4.readBox(ref source, box.end)
            if entry.kind == ItemEntryId
            {
                var info        = .reader(entry)
                let infoVersion = try readVersion(ref info, 3)
                if infoVersion >= 2
                {
                    let item = try .ensureItem(try readItemId(ref info, infoVersion == 3))
                    if item.kind
                    {
                        fail InvalidFormatError{"HEIF repeats an image item definition"}
                    }

                    item.protection = try info.readBigEndian!{u16}()
                    item.kind       = try info.readBigEndian!{u32}()
                }
            }

            try source.seek(entry.end)
        }
    }

    private mtd readLocations(box: Mp4.Box) fail
    {
        var stream     = .reader(box)
        let version    = try readVersion(ref stream, 2)
        let sizes      = try stream.readBigEndian!{u16}()
        let offsetSize = cast(u32, sizes >> 12)
        let lengthSize = cast(u32, (sizes >> 8) & 15)
        let baseSize   = cast(u32, (sizes >> 4) & 15)
        let indexSize  = version != 0 ? cast(u32, sizes & 15) : 0_u32
        if offsetSize > 8 or lengthSize > 8 or baseSize > 8 or indexSize > 8
        {
            fail UnsupportedFormatError{"HEIF item location fields exceed 64 bits"}
        }

        let count       = try readItemId(ref stream, version == 2)
        var extentTotal = 0_u32
        if count > MaxItems
        {
            fail UnsupportedFormatError{"HEIF exceeds the image item limit"}
        }

        for _ in count
        {
            let item = try .ensureItem(try readItemId(ref stream, version == 2))
            if item.hasLocation
            {
                fail InvalidFormatError{"HEIF repeats an image item location"}
            }

            item.hasLocation   = true
            item.construction  = version != 0 ? (try stream.readBigEndian!{u16}()) & 15 : 0_u16
            item.dataReference = try stream.readBigEndian!{u16}()
            let base        = try readSized(ref stream, baseSize)
            let extentCount = cast(u32, try stream.readBigEndian!{u16}())
            extentTotal += extentCount
            if extentTotal > MaxReferences
            {
                fail UnsupportedFormatError{"HEIF exceeds the item extent limit"}
            }

            for _ in extentCount
            {
                discard try readSized(ref stream, indexSize)
                let offset = try readSized(ref stream, offsetSize)
                let length = try readSized(ref stream, lengthSize)
                if offset > U64.Max - base
                {
                    fail InvalidFormatError{"HEIF item location overflows its offset"}
                }

                item.extents.add(Extent{base + offset, length})
            }
        }
    }

    private mtd readReferences(box: Mp4.Box) fail
    {
        var stream  = .reader(box)
        let version = try readVersion(ref stream, 1)
        var source  = try .boxSource(box, 4)
        var total   = 0_u32
        while source.position() < box.end
        {
            let reference = try Mp4.readBox(ref source, box.end)
            try source.seek(reference.end)
            if reference.kind != DerivedImageId and
               reference.kind != AuxiliaryId and
               reference.kind != PremultipliedId and
               reference.kind != ThumbnailId and
               reference.kind != DescriptionId
            {
                continue
            }

            var entries = .reader(reference)
            let from    = try readItemId(ref entries, version != 0)
            let count   = cast(u32, try entries.readBigEndian!{u16}())
            total += count
            if total > MaxReferences
            {
                fail UnsupportedFormatError{"HEIF exceeds the image reference limit"}
            }

            if reference.kind == DerivedImageId
            {
                let item = try .ensureItem(from)
                for _ in count
                {
                    item.sources.add(try readItemId(ref entries, version != 0))
                }
            }
            else
            {
                var list = ref .descriptions
                switch reference.kind
                {
                case AuxiliaryId:     list = ref .auxiliary
                case PremultipliedId: list = ref .premultiplied
                case ThumbnailId:     list = ref .thumbnails
                }

                for _ in count
                {
                    list.add(ItemReference{from, try readItemId(ref entries, version != 0)})
                }
            }
        }
    }

    private mtd readProperties(box: Mp4.Box) fail
    {
        var source = try .boxSource(box, 0)
        while source.position() < box.end
        {
            let child = try Mp4.readBox(ref source, box.end)
            if child.kind == PropertyIdsId
            {
                if .properties.count
                {
                    fail InvalidFormatError{"HEIF repeats the item property table"}
                }

                var entries = try .boxSource(child, 0)
                while entries.position() < child.end
                {
                    if .properties.count == MaxProperties
                    {
                        fail UnsupportedFormatError{"HEIF exceeds the item property limit"}
                    }

                    let property = try Mp4.readBox(ref entries, child.end)
                    .properties.add(property)
                    try entries.seek(property.end)
                }
            }
            else if child.kind == AssociationsId
            {
                try .readAssociations(child)
            }

            try source.seek(child.end)
        }
    }

    private mtd readAssociations(box: Mp4.Box) fail
    {
        var stream  = .reader(box)
        let header  = try stream.readBigEndian!{u32}()
        let version = header >> 24
        if version > 1
        {
            fail UnsupportedFormatError{"HEIF item property associations use an unknown version"}
        }

        let count = try stream.readBigEndian!{u32}()
        if count > MaxItems
        {
            fail UnsupportedFormatError{"HEIF exceeds the item property association limit"}
        }

        let wide = (header & 1) != 0
        for _ in count
        {
            let item = try .ensureItem(try readItemId(ref stream, version != 0))
            let associationCount = try stream.readNative!{u8}()
            if item.associations.count + cast(u64, associationCount) > 255
            {
                fail UnsupportedFormatError{"HEIF exceeds the per-image property limit"}
            }

            for _ in associationCount
            {
                if wide
                {
                    item.associations.add(try stream.readBigEndian!{u16}())
                }
                else
                {
                    let entry = cast(u16, try stream.readNative!{u8}())
                    item.associations.add((entry & 0x7F) | ((entry & 0x80) << 8))
                }
            }
        }
    }

    // Borrow one extent directly or assemble an optional prefix and the image item extents.
    mtd const itemBytes(item: *const Item, storage: *Array!{u8}, prefix: [..] const u8 = "")->[..] const u8 fail
        where result from me or storage
    {
        if not item.extents.count
        {
            fail InvalidFormatError{"HEIF image item has no data extents"}
        }

        var data = .bytes
        if item.construction == 1
        {
            if not .itemData.kind
            {
                fail InvalidFormatError{"HEIF image item requires a missing data box"}
            }

            data = .bytes[.itemData.data until .itemData.end]
        }

        storage.clear()
        if prefix.count
        {
            storage.add(prefix)
        }

        for extent in item.extents
        {
            if extent.offset > data.count
            {
                fail InvalidFormatError{"HEIF image item starts beyond its data source"}
            }

            let size = extent.size ? extent.size : data.count - extent.offset
            if size > data.count - extent.offset or size > .bytes.count - storage.count
            {
                fail InvalidFormatError{"HEIF image item exceeds its data source"}
            }

            let bytes = data[extent.offset until extent.offset + size]
            if item.extents.count == 1 and not prefix.count
            {
                return bytes
            }

            storage.add(bytes)
        }

        return storage.toSlice()
    }
}

func readVersion(stream: *ByteStream, maxVersion: u32)->u32 fail
{
    let version = (try stream.readBigEndian!{u32}()) >> 24
    if version > maxVersion
    {
        fail UnsupportedFormatError{"HEIF box uses an unknown version"}
    }

    return version
}

private func readItemId(stream: *ByteStream, wide: bool)->u32 fail
{
    if wide
    {
        return try stream.readBigEndian!{u32}()
    }

    return cast(u32, try stream.readBigEndian!{u16}())
}

func readSized(stream: *ByteStream, size: u32)->u64 fail
{
    var value = 0_u64
    for _ in size
    {
        value = (value << 8) | cast(u64, try stream.readNative!{u8}())
    }

    return value
}
