#global #[Swag.StrictSafety]
#global internal
#global namespace Elf

using Core

const LibraryC = "libc.so.6"

// Names a version of a function of the C library.
private struct FunctionVersion
{
    name, version: string
}

// Functions of the C library for x86-64 that changed since its first version, with the one to use.
//
// The loader gives the oldest function to a program that names no version: `realpath` then refuses a null
// buffer, and `regexec` ignores some of its flags. Each version here is the first one that behaves as the
// headers of today state, so that a program also starts with an older library.
private const Versions: [28] FunctionVersion = [
    {"fmemopen",                    "GLIBC_2.22"},
    {"glob",                        "GLIBC_2.27"},
    {"glob64",                      "GLIBC_2.27"},
    {"memcpy",                      "GLIBC_2.14"},
    {"nftw",                        "GLIBC_2.3.3"},
    {"nftw64",                      "GLIBC_2.3.3"},
    {"posix_spawn",                 "GLIBC_2.15"},
    {"posix_spawnp",                "GLIBC_2.15"},
    {"pthread_attr_getaffinity_np", "GLIBC_2.3.4"},
    {"pthread_attr_setaffinity_np", "GLIBC_2.3.4"},
    {"pthread_cond_broadcast",      "GLIBC_2.3.2"},
    {"pthread_cond_destroy",        "GLIBC_2.3.2"},
    {"pthread_cond_init",           "GLIBC_2.3.2"},
    {"pthread_cond_signal",         "GLIBC_2.3.2"},
    {"pthread_cond_timedwait",      "GLIBC_2.3.2"},
    {"pthread_cond_wait",           "GLIBC_2.3.2"},
    {"pthread_getaffinity_np",      "GLIBC_2.3.4"},
    {"pthread_setaffinity_np",      "GLIBC_2.3.4"},
    {"quick_exit",                  "GLIBC_2.24"},
    {"realpath",                    "GLIBC_2.3"},
    {"regexec",                     "GLIBC_2.3.4"},
    {"sched_getaffinity",           "GLIBC_2.3.4"},
    {"sched_setaffinity",           "GLIBC_2.3.4"},
    {"timer_create",                "GLIBC_2.3.3"},
    {"timer_delete",                "GLIBC_2.3.3"},
    {"timer_getoverrun",            "GLIBC_2.3.3"},
    {"timer_gettime",               "GLIBC_2.3.3"},
    {"timer_settime",               "GLIBC_2.3.3"}]

// Lists the versions that the imports of a program ask the C library for.
struct VersionTable
{
    symbols: Array!{u16}        // Number of the version of each symbol of the loader, or nothing when none has one
    names:   Array!{string}     // Versions, whose numbers start at [[FirstVersion]]
}

private const GlobalVersion = 1_u16     // A symbol without a version
private const FirstVersion  = 2_u16

impl VersionTable
{
    // Finds the version of each import. Symbol zero is the empty one, and the exports come last.
    mtd find(program: *const Native.Program, symbolCount: u64)
        where ends .names
        where ends .symbols
    {
        for ref import, i in program.imports where import.library == LibraryC
        {
            for ref known in Versions where known.name == import.symbol
            {
                if .symbols.isEmpty()
                {
                    .symbols.resize(symbolCount + 1)
                    .symbols.fill(GlobalVersion)
                    .symbols[0] = 0
                }

                var number = .names.count
                for name, j in .names where name == known.version
                {
                    number = j
                }

                if number == .names.count
                {
                    .names.add(known.version)
                }

                .symbols[i + 1] = FirstVersion + cast(u16, number)
            }
        }
    }

    // Returns the table that the loader checks, given the places in the names of the library and of the versions.
    mtd const needs(library: u32, places: [..] const u32)->Array!{u8}
    {
        const EntrySize = 16_u32

        var result: #returntype
        result.addLittleEndian(1_u16)
        result.addLittleEndian(cast(u16, .names.count))
        result.addLittleEndian(library)
        result.addLittleEndian(EntrySize)
        result.addLittleEndian(0_u32)
        for name, i in .names
        {
            result.addLittleEndian(hashOf(name))
            result.addLittleEndian(0_u16)
            result.addLittleEndian(FirstVersion + cast(u16, i))
            result.addLittleEndian(places[i])
            result.addLittleEndian(i + 1 < .names.count ? EntrySize : 0_u32)
        }

        return result
    }
}

// Returns the number by which the loader looks for a name.
func hashOf(name: string)->u32
{
    var hash = 0_u32
    for byte in cast([..] const u8, name)
    {
        hash = (hash << 4) + #wrap byte
        let high = hash & 0xF000_0000
        hash = (hash ^ (high >> 24)) & ~high
    }

    return hash
}
