#global #[Swag.StrictSafety]

using Core, Core.Errors

// Converts a gain in decibels to a linear amplitude ratio.
//
// Values at or below `-100 dB` map to silence. NaN remains NaN; positive decibel values may
// produce gains above one.
public func decibelsToLinearGain(decibels: f32)->f32
{
    if Math.isNaN(decibels)
    {
        return decibels
    }

    if decibels <= -100
    {
        return 0.0
    }

    return Math.pow(10.0, decibels / 20.0)
}

// Converts a linear amplitude ratio to decibels.
//
// Zero and negative inputs map to `-100 dB`. NaN remains NaN.
public func linearGainToDecibels(gain: f32)->f32
{
    if Math.isNaN(gain)
    {
        return gain
    }

    if gain <= 0.0
    {
        return -100.0
    }

    return 20.0 * Math.log10(gain)
}

internal func voicePanMatrix(sourceChannels: u32, pan: f32)->[4] f32 fail
{
    if not Math.isFinite(pan)
    {
        fail BadParameterError{"pan must be finite"}
    }

    if sourceChannels == 0 or sourceChannels > 2
    {
        fail BadParameterError{"stereo pan supports mono and stereo sources"}
    }

    let clamped = Math.clamp(pan, -1, 1)
    var matrix: [4] f32
    if sourceChannels == 1
    {
        matrix[0] = Math.sqrt((1 - clamped) * 0.5)
        matrix[1] = Math.sqrt((1 + clamped) * 0.5)
    }
    else
    {
        matrix[0] = clamped <= 0 ? 1 : 1 - clamped
        matrix[1] = 0
        matrix[2] = 0
        matrix[3] = clamped >= 0 ? 1 : 1 + clamped
    }

    return matrix
}
