#global namespace Blender

using Core

struct TrackRoute
{
    isValid:  bool
    path:     AnimationPath
    property: MotionProperty
}

// Reads Blender's RNA collection syntax without evaluating the path. Escaped quotes and
// backslashes are part of the authored bone or shape-key name.
func indexedPath(text, prefix: string)->struct {name: String, property: String}
{
    if not Utf8.startsWith(text, prefix)
    {
        return {String{}, String{}}
    }

    var name: String
    var index = prefix.count
    while index < text.count
    {
        if text[index] == '"'
        {
            if index + 3 < text.count and text[index + 1] == ']' and text[index + 2] == '.'
            {
                return {name, String.from(text[index + 3 until])}
            }

            return {String{}, String{}}
        }

        if text[index] == '\\'
        {
            index += 1
            if index == text.count or (text[index] != '\\' and text[index] != '"')
            {
                return {String{}, String{}}
            }
        }

        name += text[index until index + 1]
        index += 1
    }

    return {String{}, String{}}
}

func transformRoute(path: string, component: u64, mode: s16, bone: bool)->TrackRoute
{
    switch path
    {
    case "location":       return {component < 3, .Translation, .Location}
    case "delta_location": return {not bone and component < 3, .Translation, .DeltaLocation}
    case "scale":          return {component < 3, .Scale, .Scale}
    case "delta_scale":    return {not bone and component < 3, .Scale, .DeltaScale}

    case "rotation_euler":
        return {mode > 0 and component < 3, .Rotation, .Rotation}

    case "rotation_quaternion":
        return {mode == 0 and component < 4, .Rotation, .Rotation}

    case "rotation_axis_angle":
        return {mode == -1 and component < 4, .Rotation, .Rotation}

    case "delta_rotation_euler":
        return {not bone and mode > 0 and component < 3, .Rotation, .DeltaRotation}

    case "delta_rotation_quaternion":
        return {not bone and mode == 0 and component < 4, .Rotation, .DeltaRotation}

    default:
        return {}
    }
}
