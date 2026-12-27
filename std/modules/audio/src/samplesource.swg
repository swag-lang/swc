#global #[Swag.StrictSafety]
#global public

// Produces the interleaved Float32 samples of a sound as a voice plays it.
//
// Implement it to play samples that are computed rather than stored: a synthesizer, a test tone,
// or a mix. [[Audio.SoundFile.fromSource]] turns a source into a sound any [[Audio.Voice]] can
// play, pause and seek.
interface ISampleSource
{
    // Fills `samples` with the sample frames that start at `firstFrame`.
    //
    // Full scale is one, and the voice plays what goes beyond it as it is.
    // `samples` holds whole interleaved frames and never reaches past the frame count declared to
    // [[Audio.SoundFile.fromSource]]. A `firstFrame` that does not continue the previous call is a
    // seek or a loop. The audio update thread calls this ahead of what is heard, so an
    // implementation shares its state with other threads under its own lock and returns quickly.
    mtd readFrames(firstFrame: u64, samples: [..] f32)
}
