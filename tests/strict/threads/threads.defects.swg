#global #[Swag.StrictSafety]
#global private
using Core

// Defects of this repository between threads, reduced to what was wrong.

// Four children that wait for each other: the pool can run fewer of them, and nobody starts the last one.
func barrierInThePool() fail
{
    var barrier: Swag.Barrier
    barrier.setParticipants(4)
    var group: Swag.TaskGroup
    for _ in 4
    {
        group.spawn(func|ref barrier|() { discard barrier.arrive() })     // swc-expected-error {{strict_err_unbounded_wait}}
    }

    try group.join()
}

struct Voice
{
    #[Swag.View]
    buffer:    [..] f32 = []
    isPlaying: bool
}

// The thread of the audio driver fed a voice while the caller read whether it was playing.
func feeds(task: *Swag.Task!{void}, voice: *Voice)->bool
{
    task.submit(func|voice|() { voice.isPlaying = false })
    let isPlaying = voice.isPlaying     // swc-expected-error {{strict_err_lent_storage}}
    task.wait()
    return isPlaying
}

// Right.
func feedsFirst(task: *Swag.Task!{void}, voice: *Voice)->bool
{
    task.submit(func|voice|() { voice.isPlaying = false })
    task.wait()
    return voice.isPlaying
}

struct Driver
{
    voices: Array!{Voice}
}

// The voices were released while the thread of the system still read their buffers.
func stops(driver: *Driver, mixer: *Swag.Task!{void})
{
    mixer.submit(func|driver|() { discard driver.voices.count })
    driver.voices.clear()     // swc-expected-error {{strict_err_lent_storage}}
    mixer.wait()
}
