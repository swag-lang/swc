#global internal
#global namespace Viewers.Epub

using Core

private const ProtectionSourceLimit = 4 * 1024 * 1024_u64
private const ProtectionLimit       = 16 * 1024_u64

// How the bytes of one packaged file differ from the file itself.
enum ResourceMask
{
    Idpf        // The font mangling of the EPUB specification.
    Adobe       // The older font mangling of Adobe's tools.
    Unknown     // Encryption this reader holds no key for, normally a lending or store protection.
}

// The package identifiers the font mangling derives its keys from.
struct PublicationIdentity
{
    unique: String     // The identifier the package element elects.
    uuid:   String     // The 32 hexadecimal digits of the first UUID among all identifiers.
}

// The files `META-INF/encryption.xml` declares as altered, with the keys that restore its fonts.
struct Protection
{
    private
    {
        masks:    HashTable!{String, ResourceMask}
        idpfKey:  Array!{u8}
        adobeKey: Array!{u8}
    }
}

impl PublicationIdentity
{
    // Retains one package identifier for the key derivations.
    mtd add(value: string, elected: bool)
    {
        if elected and .unique.isEmpty()
        {
            .unique = value
        }

        if .uuid.isEmpty()
        {
            var digits: String
            for character in Utf8.startsWith(value, "urn:uuid:", .Latin1NoCase) ? value[9 to] : value where character != '-'
            {
                if not Latin1.isHexDigit(character)
                {
                    return
                }

                digits.append(character)
            }

            if digits.count == 32
            {
                .uuid = #move digits
            }
        }
    }
}

impl Protection
{
    // Reads the declaration of a container. A package without one has nothing altered.
    func load(fileName: string, archive: *const Archive.Zip, identity: PublicationIdentity)->Protection fail
    {
        let entry = archive.tryFindEntry("META-INF/encryption.xml")
        if not entry or entry.isDirectory
        {
            return {}
        }

        if entry.uncompressedSize > ProtectionSourceLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_TooLarge}
        }

        let bytes  = try Archive.Zip.loadEntry(fileName, entry)
        var result = Protection.parse(cast(string, bytes.toSlice()))

        // The key is the digest of the identifier without any of its white space.
        var identifier: String
        for character in identity.unique.toString() where not Latin1.isSpace(character)
        {
            identifier.append(character)
        }

        if not identifier.isEmpty()
        {
            for word in Hash.Sha1.compute(identifier.toSlice())
            {
                for shift in [24_u32, 16_u32, 8_u32, 0_u32]
                {
                    result.idpfKey.add(cast(u8, (word >> shift) & 0xFF))
                }
            }
        }

        for index in identity.uuid.count / 2
        {
            let value = catch StrConv.toU32(Format.toString("0x%", identity.uuid.toString()[index * 2 until index * 2 + 2]).toString()) orelse 0_u32
            result.adobeKey.add(cast(u8, value))
        }

        return result
    }

    // Reads the altered files and their methods. A damaged declaration keeps what precedes the
    // damage, so an unrelated fault cannot close a readable book.
    func parse(source: string)->Protection
    {
        var result: #returntype
        var scan   = Package.Scanner.create(source)
        var token:  Package.Token
        var method = ResourceMask.Unknown
        while scan.next(ref token)
        {
            if token.kind != .Start
            {
                continue
            }

            if token.isElement("EncryptedData")
            {
                method = .Unknown
            }
            else if token.isElement("EncryptionMethod")
            {
                switch token.attribute("Algorithm") orelse ""
                {
                case "http://www.idpf.org/2008/embedding": method = .Idpf
                case "http://ns.adobe.com/pdf/enc#RC":     method = .Adobe
                default: method = .Unknown
                }
            }
            else if token.isElement("CipherReference") and result.masks.count < ProtectionLimit
            {
                let target = NavigationEntry.resolve("", token.attribute("URI") orelse "")
                if not target.path.isEmpty()
                {
                    result.masks.add(target.path, method)
                }
            }
        }

        return result
    }

    // Reports whether a file is encrypted in a way this reader cannot undo.
    mtd const isLocked(path: string)->bool
    {
        let mask = .masks.tryFind(String.from(path))
        return mask != null and mask.value == .Unknown
    }

    // Restores the masked head of a font in place. Other files are left as they are.
    mtd const restore(path: string, bytes: [..] u8)
    {
        let mask = .masks.tryFind(String.from(path))
        if not mask or mask.value == .Unknown
        {
            return
        }

        let idpf = mask.value == .Idpf
        let key  = idpf ? .idpfKey.toSlice() : .adobeKey.toSlice()
        if not key.count
        {
            return
        }

        for index in Math.min(bytes.count, idpf ? 1040_u64 : 1024_u64)
        {
            bytes[index] ^= key[index % key.count]
        }
    }
}
