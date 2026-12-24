#global private

struct Value { first, second: u64 }
alias Reader = func(Value)->u64

#[Swag.NoInline]
func read(value: Value)->u64 => value.first

func restoredReader()->u64
{
    let address      = cast(*void, ref read)
    let callback     = cast(Reader, address)
    var value: Value = Value{first: 383}
    return callback(value)
}

func restoredEncodedReader()->u64
{
    let encoded      = cast(u64, cast(*void, ref read))
    let callback     = cast(Reader, cast(*void, encoded))
    var value: Value = Value{first: 389}
    return callback(value)
}

const RESTORED_READER         = #run restoredReader()
const RESTORED_ENCODED_READER = #run restoredEncodedReader()

#test
{
    let direct  = restoredReader()
    let encoded = restoredEncodedReader()
    Swag.require(direct == 383 and RESTORED_READER == direct)
    Swag.require(encoded == 389 and RESTORED_ENCODED_READER == encoded)
}

struct ReaderBox { callback: Reader }

func restoredReaderStorage()->u64
{
    var box:   ReaderBox = ReaderBox{callback: ref read}
    let encoded          = cast(u64, ref box)
    let restored         = cast(*ReaderBox, cast(*void, encoded))
    var value: Value     = Value{first: 409}
    return restored.callback(value)
}

const RESTORED_STORAGE = #run restoredReaderStorage()

#test
{
    let result = restoredReaderStorage()
    Swag.require(result == 409 and RESTORED_STORAGE == result)
}

#[Swag.ExportType(.Methods)]
struct ReflectedReader {}

impl ReflectedReader
{
    func readValue(value: Value)->u64 => value.first
}

func reflectedReader()->u64
{
    const info = assume cast(*const Swag.TypeInfoStruct, #typeof(ReflectedReader))
    let entry        = info.methods![0]
    let callback     = cast(Reader, unwrap entry.value)
    var value: Value = Value{first: 419}
    return callback(value)
}

const REFLECTED_READER = #run reflectedReader()

#test
{
    let result = reflectedReader()
    Swag.require(result == 419 and REFLECTED_READER == result)
}
