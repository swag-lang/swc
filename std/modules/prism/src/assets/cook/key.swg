#global public
#global namespace Cook

using Swag, Core

// Version of the way keys are computed; part of every key.
const KeyVersion = 1_u32

// A kind of cooked result: a name and the version of its output.
//
// Raise the version whenever the output of the cooker changes for the same inputs, so that the
// results of the previous version are no longer found. The name is part of the file name of each
// result; keep it short, lowercase, and free of path separators.
struct Cooker
{
    public
    {
        name:    string = ""     // Name of the kind, a static string.
        version: u32             // Version of the output.
    }
}

impl Cooker
{
    // Returns the producer identity a pack of this cooker carries ([[Prism.Streaming.Pack.Index.producer]]).
    mtd const producer()->u64
    {
        let version: [1] u32 = [.version]
        let seed = Hash.xxHash64(.name, KeyVersion)
        return Hash.xxHash64(Swag.makeSlice(cast([*] const u8, version.buffer), #sizeof(version)), seed)
    }
}

// Identity of a cooked result: an MD5 digest of everything the result depends on.
struct Key
{
    public digest: Hash.Md5.Digest     // The 16 bytes of the digest.
}

impl Key
{
    // Returns whether the key is the zero key, which no recipe produces.
    mtd const isEmpty()->bool
    {
        for byte in .digest where byte
        {
            return false
        }

        return true
    }

    // Returns whether both keys are equal.
    mtd const opEquals(other: Key)->bool => Memory.compare(.digest.buffer, other.digest.buffer, #sizeof(Hash.Md5.Digest)) == 0

    // Returns the key as 32 lowercase hexadecimal digits.
    mtd const toString()->String => Hash.Md5.toString(.digest)

    // Returns the first 8 bytes of the key as a little-endian number.
    //
    // It is the key a pack stores in its header ([[Prism.Streaming.Pack.Index.key]]).
    mtd const value64()->u64
    {
        var result: u64
        Memory.copy(ref result, .digest.buffer, #sizeof(u64))
        return Math.littleEndianToNative(result)
    }

    // Returns the key written as 32 hexadecimal digits by [[Prism.Cook.Key.toString]].
    //
    // Fails with [[Core.Errors.InvalidFormatError]] when `text` is not 32 hexadecimal digits.
    func parse(text: string)->Key fail
    {
        if text.count != 32
        {
            fail Errors.InvalidFormatError{"a cook key has 32 hexadecimal digits"}
        }

        var result: #returntype
        for index in 16
        {
            let high = try digitOf(text[index * 2])
            let low  = try digitOf(text[index * 2 + 1])
            result.digest[index] = cast(u8, (high << 4) | low)
        }

        return result
    }
}

private impl Key
{
    func digitOf(character: u8)->u8 fail
    {
        if character >= '0' and character <= '9'
        {
            return character - '0'
        }

        if character >= 'a' and character <= 'f'
        {
            return character - 'a' + 10
        }

        if character >= 'A' and character <= 'F'
        {
            return character - 'A' + 10
        }

        fail Errors.InvalidFormatError{"a cook key has 32 hexadecimal digits"}
    }
}

// Computes a [[Prism.Cook.Key]] from labelled values, in order.
//
// Each value is written with its label and its size, so that no two sequences of values give the
// same bytes to the digest. [[Prism.Cook.Recipe.sourceKey]] uses it; a cooker that computes a key from
// data in memory, such as an image it was given, uses it directly.
//
// ```swag
// var builder = Cook.KeyBuilder.create({name: "thumbnail", version: 1})
// builder.addNumber("size", 256)
// builder.addContent("image", Hash.Md5.compute("pixels"))
// let key = builder.finish()
// ```
struct KeyBuilder
{
    md5: Hash.Md5
}

impl KeyBuilder
{
    // Starts the key of a result of `cooker`.
    func create(cooker: Cooker)->KeyBuilder
    {
        var result: #returntype
        result.addNumber("swag cook key", KeyVersion)
        result.add("cooker", cooker.name)
        result.addNumber("version", cooker.version)
        return result
    }

    // Adds the bytes `value` under `label`.
    mtd add(label: string, value: [..] const u8)
    {
        let sizes: [2] u64 = [label.count, value.count]
        .md5.update(Swag.makeSlice(cast([*] const u8, sizes.buffer), #sizeof(sizes)))
        .md5.update(label)
        .md5.update(value)
    }

    // Adds the number `value` under `label`.
    mtd addNumber(label: string, value: u64)
    {
        let bytes: [1] u64 = [Math.nativeToLittleEndian(value)]
        .add(label, Swag.makeSlice(cast([*] const u8, bytes.buffer), #sizeof(bytes)))
    }

    // Adds the content digest of an input under `label`.
    mtd addContent(label: string, digest: Hash.Md5.Digest)->void => .add(label, digest)

    // Adds the key of a cook this one depends on under `label`.
    mtd addKey(label: string, key: Key)->void => .add(label, key.digest)

    // Returns the key of the values added.
    mtd finish()->Key
    {
        var result: #returntype
        result.digest = .md5.finalize()
        return result
    }
}
