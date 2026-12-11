#global if #command == Swag.CompilerCommand.Test
#global internal

using Swag, Core

func audioAssertFloat(actual, expected: f32, epsilon = 0.0001_f32)
{
    Swag.require(Math.isEqualEpsilon(actual, expected, epsilon))
}

func audioAssertBufferBytes(actual: maybe [*] void, actualSize: u64, expected: [..] const u8)
{
    Swag.require(actualSize == expected.count)
    Swag.require(Slice.equals(Swag.makeSlice(cast(maybe [*] const u8, actual), actualSize), expected))
}

func audioAssertSamples(actual: [..] const u8, expected: [..] const s16)
{
    Swag.require(actual.count == expected.count * #sizeof(s16))
    let samples = cast([*] const s16, actual.buffer)
    for index in expected.count
    {
        Swag.require(samples[index] == expected[index])
    }
}

// Returns the OWNED path: a 'string' view would dangle as soon as the intermediate
// 'Path.combine' results are dropped (caught by the owner-view escape analysis).
func audioGetTestFixturePath(fileName: string, loc = #callerlocation)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let fixtureRoot   = Path.combine(testSourceRoot(loc), "fixtures")
    let extensionRoot = Path.combine(fixtureRoot, String.toLower(extension[1 to]))
    let path          = Path.combine(extensionRoot, fileName)
    Swag.require(File.exists(path))
    return path
}

func audioDecodePcmToPcm16(sourceEncoding: SoundFileEncoding,
                           source: [..] u8,
                           destinationCapacity: u64)->{ destination: Array!{u8}, progress: CodecProgress } fail
{
    var codec: CodecPcmToPcm16
    let allocator = unwrap Swag.getContext().allocator
    codec.configure(sourceEncoding, .Pcm16, #typeof(CodecPcmToPcm16), allocator)

    var result: #returntype
    result.destination.resize(destinationCapacity)
    let itf: ICodec       = ref codec
    let destinationBuffer = result.destination.storage()
    result.progress = try itf.decode(destinationBuffer, result.destination.count, source.buffer, source.count)
    return result
}

// Returns the module's test root for test cases stored under cases/<type>.

func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases")
    return ""
}
