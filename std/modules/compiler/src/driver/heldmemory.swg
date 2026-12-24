#global internal
#global namespace Driver

using Core
using Swag

#static if #os == Swag.TargetOs.Linux
{
    #[Swag.Foreign(module: "libc.so.6", link: "c", callconv: .C)]
    {
        private func mmap(address: maybe *void, size: u64, protection, flags, descriptor: s32, offset: s64)->maybe *void
        private func munmap(address: *void, size: u64)->s32
        private func mprotect(address: *void, size: u64, protection: s32)->s32
        private func madvise(address: *void, size: u64, advice: s32)->s32
    }
}

// Returns whether this system can put a file back at the address it was written from.
//
// The image also has addresses of the compiler, which only stay the same where the system never moves the program.
func holdsMemory()->bool => #os == Swag.TargetOs.Linux

// Memory at an address that does not depend on the process, so that a file can keep it with all its addresses.
//
// It is an allocator, itself at the start of that memory. It has two lives. Open, it gives its blocks and takes them back. Closed,
// it only lends what it has: several threads can change the blocks, but a new one or a larger one comes from the
// allocator of the process, and nothing goes back to it. What is closed can be written to a file, and what is read from a
// file is closed.
#[Swag.NoCopy]
struct HeldMemory
{
    private
    {
        mark:   u64             // [[HeldMark]]
        key:    u64             // What the caller asks for
        place:  u64             // Its own address
        size:   u64             // Number of bytes from the start of this record that were taken
        ready:  u64             // Number of bytes that can be used, a multiple of [[HeldStep]]
        root:   maybe *void     // What the caller finds everything from
        isOpen: bool
        turn:   Swag.Mutex               // Several threads can ask for memory
        free:   [HeldClasses] u64        // First free block of each class, which starts with the address of the next one
        spans:  [HeldSpans] HeldSpan     // Free blocks of whole pages, in the order of their addresses
        count:  u32                      // Number of them
    }
}

// A free block of whole pages.
private struct HeldSpan
{
    at, size: u64
}

private const HeldMark    = 0x3130_4C45_4857_5321_u64
private const HeldPage    = 0x1000_u64
private const HeldStep    = 0x400_0000_u64
private const HeldClasses = 32 + 28 * 4
private const HeldSpans   = 1024
private const HeldLargest = 0x1_0000_u64     // Largest block that belongs to a class

// The places. No system puts anything there by itself.
private const HeldFirst = 0x1000_0000_0000_u64
private const HeldRoom  = 0x10_0000_0000_u64
private const HeldCount = 1024_u64

impl HeldMemory
{
    // Returns an empty memory, open, at a place that depends on `key`, or null without a free place.
    func make(key: u64)->maybe *HeldMemory
    {
        // Few memories exist at the same time, so that another place is soon free.
        const Tries = 4_u64
        var place = 0_u64
        for i in Tries where place == 0
        {
            place = reserve(HeldFirst + (key + #wrap i * 0x9E37_79B9_7F4A_7C15) % HeldCount * HeldRoom)
        }

        if place == 0
        {
            return null
        }

        let result = cast(*HeldMemory, place)
        if not commit(place, HeldStep)
        {
            release(place)
            return null
        }

        // The pages are zero.
        result.mark   = HeldMark
        result.key    = key
        result.place  = place
        result.ready  = HeldStep
        result.size   = (#sizeof(HeldMemory) + 63) & ~63_u64
        result.isOpen = true
        return result
    }

    // Returns the memory that a file keeps, closed, or null when it is not one written with this key.
    func read(path: string, key: u64)->maybe *HeldMemory
    {
        #static if #os == Swag.TargetOs.Linux
        {
            const ReadWrite    = 3_s32
            const PrivateFixed = 0x12_s32
            var stream = catch File.openRead(path) { return null; }
            let size   = catch stream.size() { return null; }
            var head: [4] u64
            if size < HeldPage or
               not (catch stream.readExact(Swag.makeSlice(cast([*] u8, ref head[0]), #sizeof(head))) orelse false) or
               head[0] != HeldMark or
               head[1] != key or
               head[2] - #wrap HeldFirst >= HeldCount * HeldRoom or
               head[2] % HeldRoom != 0 or
               pagesOf(head[3]) != size
            {
                return null
            }

            let place = reserve(head[2])
            if place == 0
            {
                return null
            }

            // The pages come when something looks at them, and the file never changes.
            let file = catch stream.nativeFileDescriptor() orelse -1
            if cast(u64, mmap(cast(*void, place), size, ReadWrite, PrivateFixed, file, 0)) != place
            {
                release(place)
                return null
            }

            return cast(*HeldMemory, place)
        }
        else
        {
            discard path
            discard key
            return null
        }
    }

    // Writes everything to a file, which only exists once it is whole. Returns whether it is there.
    mtd save(path: string)->bool
    {
        Swag.assert(not .isOpen)
        let made = Format.toString("%.%", path, Env.Process.currentProcessId())
        catch .write(made)
        {
            discard catch File.delete(made)
            return false
        }

        catch File.move(path, made)
        {
            discard catch File.delete(made)
            return false
        }

        return true
    }

    // The pages of the free blocks have nothing to keep: the file has holes there.
    private mtd const write(path: string) fail
    {
        const Part = 0x100_0000_u64
        let first  = cast([*] const u8, me)
        let end    = pagesOf(.size)
        var stream = try File.openWrite(path)
        try stream.resize(end)
        var at = 0_u64
        for i in cast(u64, .count) + 1
        {
            let last = i < .count ? .spans[i].at - cast(u64, me) : end
            while at < last
            {
                let size = Math.min(last - at, Part)
                try stream.writeAllAt(at, Swag.makeSlice(first + at, size))
                at += size
            }

            at = i < .count ? last + .spans[i].size : at
        }
    }

    mtd const bytes()->u64     => .size
    mtd const isMaking()->bool => .isOpen

    mtd const content()->maybe *void => .root
    mtd setContent(value: *void) { .root = value }

    // Returns it as an allocator.
    mtd allocator()->IAllocator => Swag.makeInterface(me, HeldMemory, IAllocator)

    // Takes no more blocks from it.
    mtd close()
    {
        .isOpen = false
    }

    // Gives the memory back to the system. Nothing can look at it any more.
    mtd drop() { release(cast(u64, me)) }

    // Returns whether an address is in this memory.
    mtd const holds(address: u64)->bool => address >= cast(u64, me) and address < cast(u64, me) + HeldRoom
}

private impl HeldMemory
{
    func pagesOf(size: u64)->u64 => (size + HeldPage - 1) & ~(HeldPage - 1)

    // Returns the room of a block of whole pages. Eight sizes for each power of two let a block that grows a little each
    // time go back where the one before it was.
    func spanOf(size: u64)->u64
    {
        let step = Math.max(1_u64 << (63 - cast(u32, Swag.leadingZeros(size))) >> 3, HeldPage)
        return (size + step - 1) & ~(step - 1)
    }

    // Takes a place for this process, without any memory. Returns zero when something has it.
    func reserve(place: u64)->u64
    {
        #static if #os == Swag.TargetOs.Linux
        {
            const None = 0_s32
            const PrivateUnused = 0x10_4022_s32     // Private, anonymous, without a reserve, and never over something else
            let found = cast(u64, mmap(cast(*void, place), HeldRoom, None, PrivateUnused, -1, 0))
            if found == place
            {
                return place
            }

            if found != Swag.U64.Max
            {
                // An old system only takes the address as an advice.
                release(found)
            }

            return 0
        }
        else
        {
            discard place
            return 0
        }
    }

    func release(place: u64)
    {
        #static if #os == Swag.TargetOs.Linux
        {
            discard munmap(cast(*void, place), HeldRoom)
        }
        else
        {
            discard place
        }
    }

    // Makes `size` bytes usable at `place`.
    func commit(place, size: u64)->bool
    {
        #static if #os == Swag.TargetOs.Linux
        {
            const ReadWrite = 3_s32
            return mprotect(cast(*void, place), size, ReadWrite) == 0
        }
        else
        {
            discard place
            discard size
            return false
        }
    }

    // Returns the class of a size, and rounds it to the one of its blocks: sixteen bytes apart, then four for each power
    // of two.
    func classOf(size: *u64)->u64
    {
        if deref size <= 512
        {
            let place = (deref size + 15) / 16 - 1
            deref size = (place + 1) * 16
            return place
        }

        let top  = 63 - cast(u32, Swag.leadingZeros(deref size - 1))
        let step = top - 2
        let part = (deref size - 1) >> step
        deref size = (part + 1) << step
        return 32 + cast(u64, top - 9) * 4 + (part & 3)
    }

    // Returns the room of the block that a request got.
    func roomOf(size: u64)->u64
    {
        var room = size
        if size > HeldLargest
        {
            return spanOf(size)
        }

        discard classOf(ref room)
        return room
    }

    // Returns a block that nothing uses, or zero without any memory left.
    mtd take(size: u64, alignment: u32)->u64
    {
        let step = cast(u64, alignment)
        var room = step > 16 ? (size + step - 1) & ~(step - 1) : size
        if room > HeldLargest or step > 64
        {
            Swag.assert(step <= HeldPage)
            room = spanOf(room)
            return .takeSpan(room)
        }

        let place = classOf(ref room)
        let known = .free[place]
        if known != 0
        {
            .free[place] = deref cast(*const u64, known)
            return known
        }

        // Each block is aligned like its size, up to the line of a processor.
        let least = Math.min(room & (~room + 1), 64)
        return .extend(room, least)
    }

    // Returns the smallest free block of whole pages that is large enough, or a new one.
    mtd takeSpan(size: u64)->u64
    {
        var best  = cast(u64, .count)
        var least = Swag.U64.Max
        for i in cast(u64, .count) where .spans[i].size >= size and .spans[i].size < least
        {
            best  = i
            least = .spans[i].size
        }

        if best == .count
        {
            return .extend(size, HeldPage)
        }

        let span   = ref .spans[best]
        let result = span.at
        span.at   += size
        span.size -= size
        if span.size == 0
        {
            .count -= 1
            for i in best until cast(u64, .count)
            {
                .spans[i] = .spans[i + 1]
            }
        }

        return result
    }

    // Returns new memory after all the rest.
    mtd extend(size, alignment: u64)->u64
    {
        let start = (.size + alignment - 1) & ~(alignment - 1)
        let end   = start + size
        if end > .ready
        {
            let wanted = (end + HeldStep - 1) & ~(HeldStep - 1)
            if wanted > HeldRoom or not commit(cast(u64, me) + .ready, wanted - .ready)
            {
                return 0
            }

            .ready = wanted
        }

        .size = end
        return cast(u64, me) + start
    }

    // Gives more room to the last block, where it is. Returns false for another one.
    mtd growLast(address, size, wanted: u64)->bool
    {
        .turn.lock()
        defer .turn.unlock()
        return address - cast(u64, me) + size == .size and .extend(wanted - size, 1) != 0
    }

    mtd give(address, size: u64)
    {
        if size > HeldLargest
        {
            .giveSpan(address, spanOf(size))
            return
        }

        var room  = size
        let place = classOf(ref room)
        deref cast(*u64, address) = .free[place]
        .free[place] = address
    }

    // Notes that whole pages are free, with those beside them.
    mtd giveSpan(address, size: u64)
    {
        #static if #os == Swag.TargetOs.Linux
        {
            // A page read again after that is zero.
            const DontNeed = 4_s32
            discard madvise(cast(*void, address), size, DontNeed)
        }

        // What is at the end is no longer taken.
        if address + size == cast(u64, me) + .size
        {
            .size -= size
            if .count != 0 and .spans[.count - 1].at + .spans[.count - 1].size == address
            {
                .count -= 1
                .size  -= .spans[.count].size
            }

            return
        }

        var i = 0_u64
        while i < .count and .spans[i].at < address
        {
            i += 1
        }

        if i > 0 and .spans[i - 1].at + .spans[i - 1].size == address
        {
            let before = ref .spans[i - 1]
            before.size += size
            if i < .count and before.at + before.size == .spans[i].at
            {
                before.size += .spans[i].size
                .count      -= 1
                for j in i until cast(u64, .count)
                {
                    .spans[j] = .spans[j + 1]
                }
            }

            return
        }

        if i < .count and address + size == .spans[i].at
        {
            .spans[i] = {address, .spans[i].size + size}
            return
        }

        // Without a place to note it, the block is lost, and its pages are empty.
        if .count < HeldSpans
        {
            for j in reversed(.count - cast(u32, i))
            {
                .spans[i + j + 1] = .spans[i + j]
            }

            .spans[i] = {address, size}
            .count    += 1
        }
    }

    // Returns the allocator of the process.
    func outer()->IAllocator => unwrap Swag.getContext().defaultAllocator
}

impl IAllocator for HeldMemory
{
    mtd impl alloc(request: *AllocatorRequest)
    {
        if not .isOpen
        {
            outer().alloc(request)
            return
        }

        .turn.lock()
        defer .turn.unlock()
        request.address = request.size == 0 ? null : cast(maybe *void, .take(request.size, request.alignment))
    }

    mtd impl realloc(request: *AllocatorRequest)
    {
        let old = cast(u64, request.address)
        if old == 0
        {
            .alloc(request)
            return
        }

        if not .holds(old)
        {
            outer().realloc(request)
            return
        }

        if request.size == 0
        {
            .free(request)
            return
        }

        let room = roomOf(request.oldSize)
        if request.size <= room and (request.size > room / 2 or not .isOpen)
        {
            return
        }

        if .isOpen and
           room > HeldLargest and
           request.size > room and
           .growLast(old, room, HeldMemory.spanOf(request.size))
        {
            return
        }

        let oldSize = request.oldSize
        .alloc(request)
        if request.address != null
        {
            Swag.memcpy(cast([*] void, request.address), cast([*] const void, old), Swag.min(oldSize, request.size))
            if .isOpen
            {
                .turn.lock()
                .give(old, oldSize)
                .turn.unlock()
            }
        }
    }

    mtd impl free(request: *AllocatorRequest)
    {
        let old = cast(u64, request.address)
        if old != 0 and not .holds(old)
        {
            outer().free(request)
        }
        else if old != 0 and .isOpen
        {
            .turn.lock()
            .give(old, request.size)
            .turn.unlock()
        }

        request.address = null
    }
}
