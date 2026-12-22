#global namespace Midi
#global internal

using Core

// The tone a patch starts from, before its filter, envelope and noise.
enum Waveform
{
    Fm          // A sine modulated by another sine.
    Saw         // Two detuned band-limited sawtooths.
    Square      // Two detuned band-limited squares.
    Drawbar     // The first partials of an organ pipe.
}

// One instrument recipe. Times are in seconds and a decay or a release ends 60 dB lower.
struct Patch
{
    waveform:     Waveform = .Fm
    gain:         f32 = 1
    attack:       f32 = 0.002
    decay:        f32 = 1
    sustain:      f32
    release:      f32 = 0.2
    ratio:        f32 = 1     // Modulator frequency, in multiples of the note.
    index:        f32         // Depth of the modulation, in radians.
    indexDecay:   f32         // Time the modulation takes to fade; zero keeps it.
    detune:       f32         // Distance between the two oscillators, in cents.
    brightness:   f32         // Cutoff of the low-pass filter in harmonics of the note; zero opens it.
    brightDecay:  f32         // Time the filter takes to close onto `brightness` from four times it.
    vibrato:      f32         // Depth of the vibrato a held note grows, in cents.
    drive:        f32         // Gain into the overdrive; zero leaves the tone clean.
    noise:        f32         // Level of the high-passed noise.
    noiseDecay:   f32         // Time the noise takes to fade; zero lets it follow the note.
    noiseCutoff:  f32 = 1500  // Cutoff of the high-pass filter of the noise, in hertz.
    fixedHertz:   f32         // Pitch of a sound that does not follow the key; zero follows it.
    sweep:        f32         // Part of the pitch added at the onset.
    sweepDecay:   f32         // Time that addition takes to fade.
    pan:          f32         // Place of the sound in the stereo image, added to the channel's.
    isOneShot:    bool        // Plays to its end whatever the length of the note.
    chokeGroup:   u8          // Percussion sounds of one non-zero group cut each other.
}

// The sound shared by each family of eight General MIDI programs.
private const Families: [16] Patch = [
    // Piano, chromatic percussion, organ, guitar.
    {gain: 0.9, decay: 5, release: 0.3, index: 1.7, indexDecay: 1.6, detune: 3, noise: 0.05, noiseDecay: 0.03},
    {gain: 0.8, decay: 2.5, release: 0.9, ratio: 3.5, index: 1.1, indexDecay: 0.6},
    {waveform: .Drawbar, gain: 0.5, attack: 0.008, sustain: 1, release: 0.06},
    {waveform: .Saw, gain: 0.8, decay: 2.6, release: 0.2, detune: 2, brightness: 2.5, brightDecay: 0.5, noise: 0.05, noiseDecay: 0.02},

    // Bass, solo strings, ensembles, brass.
    {waveform: .Saw, gain: 1, decay: 2.5, release: 0.12, detune: 1, brightness: 2.5, brightDecay: 0.25},
    {waveform: .Saw, gain: 0.65, attack: 0.07, sustain: 1, release: 0.25, detune: 2, brightness: 6, vibrato: 12},
    {waveform: .Saw, gain: 0.65, attack: 0.14, sustain: 1, release: 0.5, detune: 14, brightness: 5, vibrato: 5},
    {waveform: .Saw, gain: 0.6, attack: 0.04, decay: 0.8, sustain: 0.8, release: 0.12, detune: 3, brightness: 4, brightDecay: 0.6, vibrato: 6},

    // Reeds, pipes, leads, pads.
    {waveform: .Square, gain: 0.42, attack: 0.03, sustain: 1, release: 0.1, brightness: 6, vibrato: 8, noise: 0.01, noiseCutoff: 2500},
    {gain: 0.75, attack: 0.05, sustain: 1, release: 0.12, ratio: 2, index: 0.25, vibrato: 10, noise: 0.035, noiseCutoff: 2000},
    {waveform: .Saw, gain: 0.5, attack: 0.005, sustain: 1, release: 0.1, detune: 6, brightness: 10, vibrato: 6},
    {waveform: .Saw, gain: 0.5, attack: 0.45, sustain: 1, release: 1.2, detune: 16, brightness: 3},

    // Synthesizer effects, world instruments, tuned percussion, sound effects.
    {gain: 0.6, attack: 0.15, decay: 5, sustain: 0.4, release: 1.4, ratio: 2.01, index: 1.5, indexDecay: 3, detune: 14},
    {waveform: .Saw, gain: 0.8, decay: 1.6, release: 0.2, detune: 3, brightness: 4, brightDecay: 0.4},
    {gain: 0.9, decay: 0.9, release: 0.5, ratio: 1.41, index: 1.4, indexDecay: 0.3},
    {gain: 0.1, attack: 0.3, sustain: 1, release: 0.8, noise: 0.5, noiseCutoff: 500}]

// Returns the recipe of General MIDI program `program`, from 0: the sound of its family, moved
// where one instrument of the family is heard as another kind of sound.
func melodicPatch(program: u8)->Patch
{
    with var result: Patch = Families[(program & 0x7F) / 8]
    {
        switch program & 0x7F
        {
        case 3:                 // The honky-tonk piano is out of tune with itself.
            .detune = 18

        case 4, 5:              // An electric piano is a soft bar under a short bright tine.
            .ratio      = 14
            .index      = 0.35
            .indexDecay = 0.5
            .decay      = 4
            .noise      = 0

        case 6, 7:              // The harpsichord and the clavinet pluck their strings.
            .waveform    = .Saw
            .decay       = 1.8
            .brightness  = 8
            .brightDecay = 0.5
            .gain        = 0.6

        case 12, 13, 115:       // Wooden bars are dry.
            .ratio      = 4
            .index      = 0.6
            .indexDecay = 0.08
            .decay      = 0.6
            .release    = 0.3

        case 18:                // The rock organ runs through a hot amplifier.
            .drive = 2.5

        case 20 to 23:          // Free reeds, some of them tuned apart.
            .waveform   = .Square
            .gain       = 0.38
            .attack     = 0.03
            .brightness = 7
            .detune     = program == 22 ? 0 : 10

        case 28:                // Muted strings stop at once.
            .decay   = 0.35
            .release = 0.05

        case 29, 30:            // Overdriven and distorted guitars sustain.
            .decay       = 8
            .drive       = program == 29 ? 3 : 7
            .brightness  = 5
            .gain        = 0.45

        case 31:                // Harmonics ring alone.
            .waveform = .Fm
            .ratio    = 2
            .index    = 0.3

        case 38, 39:            // Synthesizer basses are square and closing.
            .waveform   = .Square
            .gain       = 0.7
            .sustain    = 0.4
            .brightness = 3

        case 45, 46:            // Pizzicato strings and the harp are plucked.
            .attack      = 0.002
            .sustain     = 0
            .decay       = program == 45 ? 0.4 : 2.5
            .release     = program == 45 ? 0.2 : 0.8
            .vibrato     = 0
            .brightness  = 2
            .brightDecay = 0.2
            .gain        = 0.9

        case 47:                // The timpani are struck.
            .waveform   = .Fm
            .attack     = 0.002
            .sustain    = 0
            .decay      = 1.6
            .release    = 0.8
            .brightness = 0
            .vibrato    = 0
            .ratio      = 1.5
            .index      = 0.8
            .indexDecay = 0.15
            .gain       = 1

        case 52 to 54:          // Voices are rounder than strings.
            .waveform   = .Square
            .gain       = 0.4
            .brightness = 2
            .detune     = 9
            .vibrato    = 10
            .noise      = 0.02

        case 55:                // The orchestra hit is short.
            .attack  = 0.004
            .sustain = 0
            .decay   = 0.7
            .gain    = 0.8

        case 71:                // The clarinet has the odd partials alone, the others all of them.
            .brightness = 4

        case 64 to 70:
            .waveform = .Saw
            .gain     = 0.5

        case 80:                // The square lead.
            .waveform = .Square
            .gain     = 0.35

        case 109, 111:          // The bagpipe and the shanai are blown.
            .attack      = 0.04
            .sustain     = 1
            .brightDecay = 0
            .gain        = 0.45

        case 110:               // The fiddle is bowed.
            .attack      = 0.05
            .sustain     = 1
            .brightDecay = 0
            .vibrato     = 12
            .gain        = 0.5

        case 116 to 118:        // Drums with a pitch.
            .ratio      = 1.5
            .index      = 0.9
            .indexDecay = 0.08
            .sweep      = 0.6
            .sweepDecay = 0.12
            .decay      = 0.7

        case 119:               // The reversed cymbal swells.
            .attack      = 1
            .decay       = 0.2
            .gain        = 0.1
            .noise       = 0.6
            .noiseCutoff = 5000
        }

        return result
    }
}

// The first percussion key General MIDI names, and the recipes of the 47 it names from there on.
private const FirstPercussionKey = 35_u8

private struct Percussion
{
    hertz:       f32     // Pitch of the skin, the bar or the metal; zero for noise alone.
    decay:       f32
    tone:        f32     // Level of the pitched part.
    sweep:       f32
    ratio:       f32
    index:       f32
    noise:       f32
    noiseDecay:  f32
    noiseCutoff: f32
    pan:         f32
    chokeGroup:  u8
}

private const PercussionKit: [47] Percussion = [
    {55, 0.40, 1.0, 2.0, 1.0, 0.3, 0.10, 0.02, 1500, 0, 0},           // Acoustic bass drum.
    {62, 0.32, 1.0, 2.5, 1.0, 0.4, 0.15, 0.02, 2000, 0, 0},           // Bass drum 1.
    {820, 0.05, 0.5, 0, 2.2, 1.2, 0.30, 0.04, 2000, -0.1, 0},         // Side stick.
    {190, 0.18, 0.5, 0.6, 1.6, 0.8, 0.55, 0.22, 1200, 0, 0},          // Acoustic snare.
    {0, 0.20, 0, 0, 1, 0, 0.75, 0.20, 900, 0.1, 0},                   // Hand clap.
    {225, 0.15, 0.5, 0.5, 1.8, 1.0, 0.60, 0.18, 1800, 0, 0},          // Electric snare.
    {82, 0.55, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, 0.35, 0},        // Low floor tom.
    {420, 0.07, 0.05, 0, 3.7, 4, 0.60, 0.07, 7000, -0.25, 1},         // Closed hi-hat.
    {100, 0.52, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, 0.25, 0},       // High floor tom.
    {420, 0.09, 0.05, 0, 3.7, 4, 0.50, 0.09, 6500, -0.25, 1},         // Pedal hi-hat.
    {122, 0.48, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, 0.12, 0},       // Low tom.
    {420, 0.55, 0.05, 0, 3.7, 4, 0.55, 0.55, 6500, -0.25, 1},         // Open hi-hat.
    {146, 0.44, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, 0, 0},          // Low-mid tom.
    {174, 0.40, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, -0.12, 0},      // Hi-mid tom.
    {520, 1.80, 0.06, 0, 2.7, 6, 0.45, 1.80, 3500, 0.3, 0},           // Crash cymbal 1.
    {208, 0.36, 0.9, 0.8, 1.5, 0.4, 0.06, 0.03, 1500, -0.25, 0},      // High tom.
    {640, 1.10, 0.09, 0, 3.7, 3, 0.18, 1.10, 6000, -0.35, 0},         // Ride cymbal 1.
    {380, 1.40, 0.08, 0, 2.3, 7, 0.45, 1.40, 2500, 0.35, 0},          // Chinese cymbal.
    {900, 1.20, 0.30, 0, 2.76, 1.5, 0.05, 0.40, 6000, -0.35, 0},      // Ride bell.
    {0, 0.22, 0, 0, 1, 0, 0.65, 0.22, 6500, 0.2, 0},                  // Tambourine.
    {600, 0.80, 0.06, 0, 2.7, 6, 0.45, 0.80, 4500, 0.2, 0},           // Splash cymbal.
    {560, 0.28, 0.5, 0, 1.48, 1.6, 0, 0, 1500, 0.15, 0},              // Cowbell.
    {470, 2.00, 0.06, 0, 2.9, 6, 0.42, 2.00, 3200, -0.3, 0},          // Crash cymbal 2.
    {0, 0.70, 0, 0, 1, 0, 0.40, 0.70, 2500, 0.2, 0},                  // Vibraslap.
    {690, 1.00, 0.09, 0, 3.4, 3, 0.18, 1.00, 5500, 0.35, 0},          // Ride cymbal 2.
    {420, 0.16, 0.8, 0.2, 1.6, 0.5, 0.05, 0.02, 2000, 0.3, 0},        // Hi bongo.
    {300, 0.22, 0.8, 0.2, 1.6, 0.5, 0.05, 0.02, 2000, 0.3, 0},        // Low bongo.
    {330, 0.10, 0.8, 0.2, 1.6, 0.6, 0.08, 0.02, 2000, -0.3, 0},       // Mute hi conga.
    {310, 0.32, 0.8, 0.2, 1.6, 0.5, 0.05, 0.02, 2000, -0.3, 0},       // Open hi conga.
    {220, 0.36, 0.8, 0.2, 1.6, 0.5, 0.05, 0.02, 2000, -0.3, 0},       // Low conga.
    {440, 0.34, 0.7, 0.2, 2.1, 0.9, 0.08, 0.05, 2500, 0.25, 0},       // High timbale.
    {330, 0.38, 0.7, 0.2, 2.1, 0.9, 0.08, 0.05, 2500, 0.25, 0},       // Low timbale.
    {900, 0.35, 0.5, 0, 1.51, 0.9, 0, 0, 1500, -0.35, 0},             // High agogo.
    {660, 0.38, 0.5, 0, 1.51, 0.9, 0, 0, 1500, -0.35, 0},             // Low agogo.
    {0, 0.09, 0, 0, 1, 0, 0.55, 0.09, 5000, 0.3, 0},                  // Cabasa.
    {0, 0.06, 0, 0, 1, 0, 0.60, 0.06, 6000, -0.3, 0},                 // Maracas.
    {2300, 0.12, 0.35, 0, 1, 0.2, 0.04, 0.12, 2500, 0.2, 2},          // Short whistle.
    {2300, 0.50, 0.35, 0, 1, 0.2, 0.04, 0.50, 2500, 0.2, 2},          // Long whistle.
    {0, 0.10, 0, 0, 1, 0, 0.50, 0.10, 2500, 0.25, 3},                 // Short guiro.
    {0, 0.36, 0, 0, 1, 0, 0.35, 0.36, 2500, 0.25, 3},                 // Long guiro.
    {2500, 0.07, 0.6, 0, 1.5, 0.3, 0, 0, 1500, 0.1, 0},               // Claves.
    {1050, 0.09, 0.7, 0, 1.6, 0.5, 0, 0, 1500, -0.15, 0},             // Hi wood block.
    {780, 0.11, 0.7, 0, 1.6, 0.5, 0, 0, 1500, -0.15, 0},              // Low wood block.
    {520, 0.13, 0.5, 0.3, 1, 0.5, 0, 0, 1500, 0.2, 4},                // Mute cuica.
    {400, 0.30, 0.5, 0.5, 1, 0.5, 0, 0, 1500, 0.2, 4},                // Open cuica.
    {4200, 0.10, 0.25, 0, 1.62, 1, 0, 0, 1500, 0.3, 5},               // Mute triangle.
    {4200, 1.30, 0.25, 0, 1.62, 1, 0, 0, 1500, 0.3, 5}]               // Open triangle.

// Returns whether General MIDI names a percussion sound for `key`.
func hasPercussion(key: u8)->bool => key >= FirstPercussionKey and key < FirstPercussionKey + PercussionKit.count

// Returns the recipe of the percussion sound of `key`, which [[Audio.Midi.hasPercussion]] accepts.
func percussionPatch(key: u8)->Patch
{
    Swag.assert(hasPercussion(key))
    let sound = PercussionKit[key - FirstPercussionKey]
    return {gain: sound.tone, decay: sound.decay, ratio: sound.ratio, index: sound.index, indexDecay: sound.decay,
            noise: sound.noise, noiseDecay: sound.noiseDecay, noiseCutoff: sound.noiseCutoff,
            fixedHertz: Math.max(sound.hertz, 1), sweep: sound.sweep, sweepDecay: 0.08,
            pan: sound.pan, isOneShot: true, chokeGroup: sound.chokeGroup}
}
