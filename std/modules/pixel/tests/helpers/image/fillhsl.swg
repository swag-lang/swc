#global internal

const HslGpuTestModes = [Image.FillHslType.HueVert, .HueHorz, .SaturationVert, .SaturationHorz,
                        .LightnessVert, .LightnessHorz, .GreenBlue, .RedBlue, .RedGreen]

func hslRgbPlane(mode: Image.FillHslType)->bool
{
    return mode == .GreenBlue or mode == .RedBlue or mode == .RedGreen
}
