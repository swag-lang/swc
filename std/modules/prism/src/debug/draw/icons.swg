#global #[Swag.StrictSafety]
#global namespace DebugDraw
#global public

using Core.Math, Core

// Shapes available to in-view debug draws.
enum HudIcon: u8
{
    None
    Message
    Shaders
    Meshes
    Textures
    Environment
    Memory
    Resolution
    Ready
    Warning
    Error
    VideoMemory     // Memory of the graphics card.
    Timing          // Duration of the frames.
    Storage         // Disk and caches.
    Materials
    Processor       // Main processor.
    Graphics        // Graphics processor.
    Close
}

internal const IconCount       = cast(u32, HudIcon.Close)
internal const IconBitmapSize  = AtlasEm + AtlasSpread * 2
internal const IconBitmapBytes = IconBitmapSize * IconBitmapSize * 4

private struct IconStroke
{
    a, b: Vector2
}

private const MessageStrokes: [?] IconStroke = [
    {{5, 6}, {27, 6}}, {{27, 6}, {27, 22}}, {{27, 22}, {14, 22}},
    {{14, 22}, {8, 27}}, {{8, 27}, {8, 22}}, {{8, 22}, {5, 22}}, {{5, 22}, {5, 6}},
    {{10, 12}, {22, 12}}, {{10, 17}, {19, 17}}]
private const ShaderStrokes: [?] IconStroke = [
    {{8, 8}, {24, 8}}, {{24, 8}, {24, 24}}, {{24, 24}, {8, 24}}, {{8, 24}, {8, 8}},
    {{12, 12}, {20, 12}}, {{20, 12}, {20, 20}}, {{20, 20}, {12, 20}}, {{12, 20}, {12, 12}},
    {{12, 3}, {12, 8}}, {{20, 3}, {20, 8}}, {{12, 24}, {12, 29}}, {{20, 24}, {20, 29}},
    {{3, 12}, {8, 12}}, {{3, 20}, {8, 20}}, {{24, 12}, {29, 12}}, {{24, 20}, {29, 20}}]
private const MeshStrokes: [?] IconStroke = [
    {{16, 3}, {28, 10}}, {{28, 10}, {28, 23}}, {{28, 23}, {16, 30}},
    {{16, 30}, {4, 23}}, {{4, 23}, {4, 10}}, {{4, 10}, {16, 3}},
    {{4, 10}, {16, 17}}, {{16, 17}, {28, 10}}, {{16, 17}, {16, 30}}]
private const TextureStrokes: [?] IconStroke = [
    {{8, 5}, {29, 5}}, {{29, 5}, {29, 21}},
    {{3, 10}, {25, 10}}, {{25, 10}, {25, 27}}, {{25, 27}, {3, 27}}, {{3, 27}, {3, 10}},
    {{3, 23}, {10, 17}}, {{10, 17}, {15, 22}}, {{15, 22}, {19, 18}}, {{19, 18}, {25, 24}},
    {{20, 14}, {20, 14}}]
private const EnvironmentStrokes: [?] IconStroke = [
    {{11, 7}, {21, 7}}, {{21, 7}, {25, 11}}, {{25, 11}, {25, 21}}, {{25, 21}, {21, 25}},
    {{21, 25}, {11, 25}}, {{11, 25}, {7, 21}}, {{7, 21}, {7, 11}}, {{7, 11}, {11, 7}},
    {{16, 2}, {16, 5}}, {{16, 27}, {16, 30}}, {{2, 16}, {5, 16}}, {{27, 16}, {30, 16}}]
private const MemoryStrokes: [?] IconStroke = [
    {{5, 9}, {27, 9}}, {{27, 9}, {27, 23}}, {{27, 23}, {5, 23}}, {{5, 23}, {5, 9}},
    {{10, 9}, {10, 4}}, {{16, 9}, {16, 4}}, {{22, 9}, {22, 4}},
    {{10, 23}, {10, 28}}, {{16, 23}, {16, 28}}, {{22, 23}, {22, 28}}]
private const ResolutionStrokes: [?] IconStroke = [
    {{4, 4}, {12, 4}}, {{4, 4}, {4, 12}}, {{28, 4}, {20, 4}}, {{28, 4}, {28, 12}},
    {{4, 28}, {12, 28}}, {{4, 28}, {4, 20}}, {{28, 28}, {20, 28}}, {{28, 28}, {28, 20}},
    {{11, 11}, {21, 11}}, {{21, 11}, {21, 21}}, {{21, 21}, {11, 21}}, {{11, 21}, {11, 11}}]
private const ReadyStrokes:   [?] IconStroke = [{{5, 16}, {13, 24}}, {{13, 24}, {27, 9}}]
private const WarningStrokes: [?] IconStroke = [
    {{16, 4}, {29, 27}}, {{29, 27}, {3, 27}}, {{3, 27}, {16, 4}},
    {{16, 12}, {16, 18}}, {{16, 22}, {16, 22}}]
private const ErrorStrokes: [?] IconStroke = [
    {{11, 4}, {21, 4}}, {{21, 4}, {28, 11}}, {{28, 11}, {28, 21}}, {{28, 21}, {21, 28}},
    {{21, 28}, {11, 28}}, {{11, 28}, {4, 21}}, {{4, 21}, {4, 11}}, {{4, 11}, {11, 4}},
    {{11, 11}, {21, 21}}, {{21, 11}, {11, 21}}]
private const VideoMemoryStrokes: [?] IconStroke = [
    {{3, 9}, {29, 9}}, {{29, 9}, {29, 21}}, {{29, 21}, {3, 21}}, {{3, 21}, {3, 9}},
    {{11, 13}, {11, 17}}, {{21, 13}, {21, 17}},
    {{7, 21}, {7, 26}}, {{13, 21}, {13, 26}}, {{19, 21}, {19, 26}}, {{25, 21}, {25, 26}}]
private const GraphicsStrokes: [?] IconStroke = [
    {{4, 3}, {4, 29}}, {{4, 7}, {29, 7}}, {{29, 7}, {29, 24}}, {{29, 24}, {4, 24}},
    {{14.5, 10.5}, {18.5, 10.5}}, {{18.5, 10.5}, {21.5, 13.5}}, {{21.5, 13.5}, {21.5, 17.5}}, {{21.5, 17.5}, {18.5, 20.5}},
    {{18.5, 20.5}, {14.5, 20.5}}, {{14.5, 20.5}, {11.5, 17.5}}, {{11.5, 17.5}, {11.5, 13.5}}, {{11.5, 13.5}, {14.5, 10.5}}]
private const TimingStrokes: [?] IconStroke = [
    {{11, 4}, {21, 4}}, {{21, 4}, {28, 11}}, {{28, 11}, {28, 21}}, {{28, 21}, {21, 28}},
    {{21, 28}, {11, 28}}, {{11, 28}, {4, 21}}, {{4, 21}, {4, 11}}, {{4, 11}, {11, 4}},
    {{16, 9}, {16, 17}}, {{16, 17}, {21, 20}}]
private const StorageStrokes: [?] IconStroke = [
    {{4, 5}, {28, 5}}, {{28, 5}, {28, 14}}, {{28, 14}, {4, 14}}, {{4, 14}, {4, 5}},
    {{4, 18}, {28, 18}}, {{28, 18}, {28, 27}}, {{28, 27}, {4, 27}}, {{4, 27}, {4, 18}},
    {{9, 9.5}, {16, 9.5}}, {{23, 9.5}, {23, 9.5}}, {{9, 22.5}, {16, 22.5}}, {{23, 22.5}, {23, 22.5}}]
private const MaterialStrokes: [?] IconStroke = [
    {{11, 4}, {21, 4}}, {{21, 4}, {28, 11}}, {{28, 11}, {28, 21}}, {{28, 21}, {21, 28}},
    {{21, 28}, {11, 28}}, {{11, 28}, {4, 21}}, {{4, 21}, {4, 11}}, {{4, 11}, {11, 4}},
    {{9, 15}, {11, 11}}, {{11, 11}, {15, 9}}]
private const CloseStrokes: [?] IconStroke = [{{9, 9}, {23, 23}}, {{23, 9}, {9, 23}}]

private func iconStrokes(icon: HudIcon)->[..] const IconStroke
{
    switch #complete icon
    {
    case .None:        return []
    case .Message:     return MessageStrokes
    case .Shaders:     return ShaderStrokes
    case .Meshes:      return MeshStrokes
    case .Textures:    return TextureStrokes
    case .Environment: return EnvironmentStrokes
    case .Memory:      return MemoryStrokes
    case .Resolution:  return ResolutionStrokes
    case .Ready:       return ReadyStrokes
    case .Warning:     return WarningStrokes
    case .Error:       return ErrorStrokes
    case .VideoMemory: return VideoMemoryStrokes
    case .Timing:      return TimingStrokes
    case .Storage:     return StorageStrokes
    case .Materials:   return MaterialStrokes
    case .Processor:   return ShaderStrokes
    case .Graphics:    return GraphicsStrokes
    case .Close:       return CloseStrokes
    }
}

internal func iconGlyph(icon: HudIcon)->u32 => GlyphCount * FaceCount + cast(u32, icon) - 1

// Rasterizes the strokes as a distance field, in the same format as the text atlas.
internal func bakeIcon(icon: HudIcon, pixels: [..] u8)
{
    let strokes = iconStrokes(icon)
    for y in IconBitmapSize
    {
        for x in IconBitmapSize
        {
            let point   = Vector2{cast(f32, x) + 0.5 - AtlasSpread, cast(f32, y) + 0.5 - AtlasSpread}
            var nearest = 10_000.0_f32
            for ref stroke in strokes
            {
                let edge   = stroke.b - stroke.a
                let offset = point - stroke.a
                let span   = Math.max(edge.dot(edge), 1)
                let along  = Math.clamp(offset.dot(edge) / span, 0, 1)
                let delta  = offset - edge * along
                nearest = Math.min(nearest, delta.dot(delta))
            }

            let signedDistance = 1.35 - Math.sqrt(nearest)
            let value = cast(u8, Math.clamp(Math.round(128 + signedDistance * 127 / AtlasSpread), 0, 255))
            let index = (y * IconBitmapSize + x) * 4
            pixels[index]     = value
            pixels[index + 1] = value
            pixels[index + 2] = value
            pixels[index + 3] = 255
        }
    }
}
