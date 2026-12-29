#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var guid: Guid64
    Swag.require(guid.isNull())

    Swag.require(Guid64.tryParse("0123456789ABCDEF", ref guid))
    Swag.require(not guid.isNull())
    Swag.require(guid.value == 0x0123456789ABCDEF_u64)
    Swag.require(guid.toString() == "0123456789ABCDEF")
    Swag.require((expect Guid64.parse("0123456789ABCDEF")) == guid)
    Swag.require((expect Guid64.parse("0x0123456789ABCDEF")) == guid)
    Swag.require(not Guid64.tryParse("A1zz", ref guid))
    Swag.require(not Guid64.tryParse("0123456789ABCDE", ref guid))
    Swag.require(not Guid64.tryParse("0123456789ABCDEG", ref guid))
    Swag.require(Hash.hash32(guid) == Hash.Crc32.compute(Slice.asBytes([guid.value])))

    guid.clear()
    Swag.require(guid.isNull())
}

#test
{
    var guid: Guid128
    Swag.require(Guid128.tryParse("01234567-89ab-cdef-1032-547698badcfe", ref guid))

    Swag.require(guid.toString() == "01234567-89ab-cdef-1032-547698badcfe")
    Swag.require((expect Guid128.parse("01234567-89AB-CDEF-1032-547698BADCFE")) == guid)
    Swag.require(not Guid128.tryParse("0123456789ab-cdef-1032-547698badcfe", ref guid))
    Swag.require(not Guid128.tryParse("01234567-89ab-cdef-1032-547698badcfz", ref guid))
    Swag.require(Hash.hash32(guid) == Hash.Crc32.compute(guid.bytes[to]))

    var copy = guid
    Swag.require(copy == guid)

    copy.clear()
    Swag.require(copy != guid)
    Swag.require(copy.isNull())
}

#test
{
    let guid = Guid128.random()
    Swag.require((guid.bytes[6] & 0xF0) == 0x40)
    Swag.require((guid.bytes[8] & 0xC0) == 0x80)
}

// A fixed clock exercises counter rollover without depending on scheduler timing.
#test
{
    var lastMilliseconds: u64
    var counter:          u32
    var initialized:      bool
    var previous:         u64
    for index in 5000
    {
        let key = Core.nextTimestampedGuidKey(1234, ref lastMilliseconds, ref counter, ref initialized)
        Swag.require(key > previous)
        if index == 4096
        {
            Swag.require(key >> 12 == 1235)
        }

        previous = key
    }
}

struct GuidRace
{
    ready: u32
    start: u32
    next:  u32
    drawn: [16] u64
}

struct Guid128Race
{
    ready: u32
    start: u32
    next:  u32
    drawn: [16] Guid128
}

func guid128RaceWorker(thread: *const Threading.Thread)
{
    #[Swag.Trusted("Only 'Thread.init' of a race runs this function, and the test waits for the thread before the value ends")]
    {
        let race = cast(*Guid128Race, unwrap thread.userParam)
        discard Swag.atomicAdd(ref race.ready, 1)
        while Swag.atomicLoad(ref race.start) == 0
        {
            Threading.Thread.yield()
        }

        let slot = Swag.atomicAdd(ref race.next, 1)
        race.drawn[slot] = Guid128.random()
    }
}

func guidRaceWorker(thread: *const Threading.Thread)
{
    #[Swag.Trusted("Only 'Thread.init' of a race runs this function, and the test waits for the thread before the value ends")]
    {
        let race = cast(*GuidRace, unwrap thread.userParam)
        discard Swag.atomicAdd(ref race.ready, 1)
        while Swag.atomicLoad(ref race.start) == 0
        {
            Threading.Thread.yield()
        }

        let slot = Swag.atomicAdd(ref race.next, 1)
        race.drawn[slot] = Guid64.random().value
    }
}

// Threads released together seed their generators within the same microsecond; each still draws
// its own identifiers, which is what keeps the temporary names of concurrent workers apart.
#test
{
    var race:    GuidRace
    var threads: [16] Threading.Thread
    for ref thread in threads
    {
        discard expect thread.init(ref guidRaceWorker, ref race)
        discard expect thread.start()
    }

    while Swag.atomicLoad(ref race.ready) != threads.count
    {
        Threading.Thread.yield()
    }

    discard Swag.atomicExchange(ref race.start, 1)
    for ref thread in threads
    {
        thread.wait()
    }

    for i in race.drawn.count
    {
        for j in i + 1 until race.drawn.count
        {
            Swag.require(race.drawn[i] != race.drawn[j])
        }
    }
}

// Concurrently started workers seed distinct per-thread generators and produce RFC 4122 UUIDs.
#test
{
    var race:    Guid128Race
    var threads: [16] Threading.Thread
    for ref thread in threads
    {
        discard expect thread.init(ref guid128RaceWorker, ref race)
        discard expect thread.start()
    }

    while Swag.atomicLoad(ref race.ready) != threads.count
    {
        Threading.Thread.yield()
    }

    discard Swag.atomicExchange(ref race.start, 1)
    for ref thread in threads
    {
        thread.wait()
    }

    for i in race.drawn.count
    {
        Swag.require((race.drawn[i].bytes[6] & 0xF0) == 0x40)
        Swag.require((race.drawn[i].bytes[8] & 0xC0) == 0x80)
        for j in i + 1 until race.drawn.count
        {
            Swag.require(race.drawn[i] != race.drawn[j])
        }
    }
}
