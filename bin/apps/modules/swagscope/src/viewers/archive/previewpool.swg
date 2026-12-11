#global internal
#global namespace Viewers.Archive

using Core

private struct PreviewReservation
{
    file:    String
    bytes:   u64
    work:    u64
    retired: bool
}

// Shares temporary storage and decoding work among all archive previews in one window.
// A child keeps its storage reservation for as long as a live viewer or history can open it.
#[Swag.NoCopy]
struct PreviewPool
{
    private
    {
        mutex:        Swag.Mutex
        reservations: Array!{PreviewReservation}
    }
}

impl PreviewPool
{
    const FileLimit    = 32_u64
    const StorageLimit = PreviewBudget.ByteLimit
    const WorkLimit    = 1024 * 1024 * 1024_u64

    mtd reserve(file: string, bytes, work: u64) fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        for index in reversed(.reservations.count) where .reservations[index].retired
        {
            .deleteReservation(index)
        }

        var reservedBytes = 0_u64
        var reservedWork  = 0_u64
        for ref reservation in .reservations
        {
            if reservation.file == file
            {
                fail Errors.BadParameterError{}
            }

            reservedBytes += reservation.bytes
            reservedWork  += reservation.work
        }

        if .reservations.count == FileLimit or bytes > StorageLimit - reservedBytes
        {
            fail PreviewLimit.SharedStorage
        }

        if work > WorkLimit - reservedWork
        {
            fail PreviewLimit.SharedWork
        }

        .reservations.add({file: String.from(file), bytes: bytes, work: work})
    }

    mtd finish(file: string, written, needsCleanup: bool)
    {
        .mutex.lock()
        defer .mutex.unlock()
        for ref reservation, index in .reservations where reservation.file == file
        {
            reservation.work = 0
            if needsCleanup
            {
                .deleteReservation(index)
            }
            else if not written
            {
                .reservations.removeAtOrdered(index)
            }

            return
        }
    }

    mtd remove(file: string)
    {
        if not file.count
        {
            return
        }

        .mutex.lock()
        defer .mutex.unlock()
        for ref reservation, index in .reservations where reservation.file == file
        {
            .deleteReservation(index)
            return
        }
    }

    private mtd deleteReservation(index: u64)
    {
        let reservation = ref .reservations[index]
        catch File.delete(reservation.file) as err
        {
            if not (err is Errors.FileNotFoundError)
            {
                reservation.retired = true
                return
            }
        }

        .reservations.removeAtOrdered(index)
    }

    mtd opDrop()
    {
        // All child workers have exited when the owning window releases its storage.
        for ref reservation in .reservations
        {
            discard catch File.delete(reservation.file)
        }
    }
}
