#global private

#[Swag.Align(64)]
struct TableRecord
{
    values: [32] u64
}

func makeWords()->[32] u64
{
    var result: [32] u64
    for index in result.count
    {
        result[index] = (index + 113) * 991
    }

    return result
}

const Words   = #run makeWords()
const Slice   = cast(const [..] u64, Words)
const Record  = TableRecord{values: Words}
const Records = [Record, Record]

#[Swag.NoInline]
func readAlignedWords(values: const [..] u64, index: u64)->u64
{
    Swag.require(cast(u64, values.buffer) % #alignof(u64) == 0)
    return values[index]
}

#[Swag.NoInline]
func readAlignedRecord(values: const [..] TableRecord, index: u64)->u64
{
    Swag.require(cast(u64, values.buffer) % #alignof(TableRecord) == 0)
    return values[0].values[index]
}

#test
{
    Swag.require(readAlignedWords(Words, 1) == 112974)
    Swag.require(readAlignedWords(Slice, 2) == 113965)
    Swag.require(readAlignedRecord(Records, 3) == 114956)
}
