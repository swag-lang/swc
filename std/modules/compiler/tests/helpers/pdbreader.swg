#global #[Swag.StrictSafety]
#global internal

using Core

private const BlockSize = 4096_u64

// Reads the parts of a `.pdb` file, each one in its blocks.
func partsOf(file: [..] const u8)->Array!{Array!{u8}}
{
    func read(file: [..] const u8, list: [..] const u8, size: u64)->Array!{u8}
    {
        var result: #returntype
        var left = size
        var at   = 0_u64
        while left
        {
            let start = Math.readLittleEndian!{u32}(list, at) * BlockSize
            let count = Math.min(left, BlockSize)
            result.add(file[start until start + count])
            left -= count
            at   += 4
        }

        return result
    }

    Swag.require(cast(string, file[until 24]) == "Microsoft C/C++ MSF 7.00")
    Swag.require(file.count == Math.readLittleEndian!{u32}(file, 40) * BlockSize)
    let root      = Math.readLittleEndian!{u32}(file, 52) * BlockSize
    let directory = read(file, file[root until root + BlockSize], Math.readLittleEndian!{u32}(file, 44))
    let count     = Math.readLittleEndian!{u32}(directory.toSlice(), 0)
    var list      = 4 + count * 4_u64
    var result: #returntype
    for i in count
    {
        let size = cast(u64, Math.readLittleEndian!{u32}(directory.toSlice(), 4 + i * 4_u64))

        // The list ends before a last part that is empty.
        result.add(size ? read(file, directory[list until directory.count], size) : Array!{u8}{})
        list += (size + BlockSize - 1) / BlockSize * 4
    }

    Swag.require(list == directory.count)
    return result
}

// Returns the place that follows the symbols of a function list, which end with the description of the build.
func symbolEnd(module: [..] const u8)->u64
{
    var at = 4_u64
    while Math.readLittleEndian!{u16}(module, at + 2) != 0x114C
    {
        at += Math.readLittleEndian!{u16}(module, at) + 2_u64
    }

    return at + Math.readLittleEndian!{u16}(module, at) + 2_u64
}
