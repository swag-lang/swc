#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Model.Unreal

using Core, Core.Errors

struct SequenceCollectionParameter
{
    key:    String
    name:   String
    curves: Array!{Prism.AnimationSampler}
}

struct SequenceCollectionClip
{
    label:      String
    index:      u32
    parameters: Array!{SequenceCollectionParameter}
}

func readSequenceCollection(package: *const Package, section: ObjectExport, collection: string,
                            range: SequenceRange, seconds: f64)->Array!{SequenceCollectionParameter} fail
{
    var result: Array!{SequenceCollectionParameter}
    var reader = try package.objectData(section)
    try package.beginObjectProperties(ref reader)
    var property: Property
    var coversPlayback = false
    while try package.readProperty(ref reader, ref property)
    {
        var field = Archive{bytes: property.data}
        switch package.name(property.nameIndex)
        {
        case "SectionRange":
            let sectionRange = try sequenceRange(ref field)
            coversPlayback = sectionRange.start <= range.start and sectionRange.end >= range.end

        case "BlendType":
            // FOptionalMovieSceneBlendType with its default value and validity flag.
            var blend: Property
            while try package.readProperty(ref field, ref blend)
            {
                if package.name(blend.nameIndex) != "bIsValid"
                {
                    fail UnsupportedFormatError{"The material collection section uses a nondefault blend mode."}
                }
            }

        case "bIsActive", "Easing":
            try validateSequenceSection(package, property)

        case "ScalarParameterNamesAndCurves":
            try readCollectionCurves(package, ref field, collection, range, seconds, 1, ref result)

        case "ColorParameterNamesAndCurves":
            try readCollectionCurves(package, ref field, collection, range, seconds, 4, ref result)

        case "BoolParameterNamesAndCurves", "Vector2DParameterNamesAndCurves", "VectorParameterNamesAndCurves",
             "TransformParameterNamesAndCurves":
            fail UnsupportedFormatError{"The material collection section contains an unsupported curve type."}

        default: break
        }
    }

    if not coversPlayback
    {
        fail UnsupportedFormatError{"The material collection section does not cover the sequence playback range."}
    }

    return #move result
}

private func readCollectionCurves(package: *const Package, reader: *Archive, collection: string, range: SequenceRange,
                                  seconds: f64, components: u32, result: *Array!{SequenceCollectionParameter}) fail
{
    let count = try package.beginStructArray(reader)
    for _ in count
    {
        try checkCancellation()
        var name: String
        var curves: [4] Prism.AnimationSampler
        var property: Property
        while try package.readProperty(reader, ref property)
        {
            var field = Archive{bytes: property.data}
            switch package.name(property.nameIndex)
            {
            case "ParameterName": name = try package.readNumberedName(ref field)
            case "ParameterCurve", "RedCurve": curves[0] = try readSequenceFloatCurve(ref field, range, seconds)
            case "GreenCurve": curves[1] = try readSequenceFloatCurve(ref field, range, seconds)
            case "BlueCurve":  curves[2] = try readSequenceFloatCurve(ref field, range, seconds)
            case "AlphaCurve": curves[3] = try readSequenceFloatCurve(ref field, range, seconds)
            default: break
            }
        }

        if name.isEmpty()
        {
            fail InvalidFormatError{"A material collection curve has no parameter name."}
        }

        var parameter = SequenceCollectionParameter{key: materialCollectionKey(collection, name), name: #move name}
        for ref curve in curves[until components]
        {
            if curve.times.isEmpty()
            {
                fail UnsupportedFormatError{"A material collection curve is missing a component."}
            }

            parameter.curves.add(#move deref curve)
        }

        result.add(#move parameter)
    }
}

// Maps each source collection curve to every imported shader that reads that parameter. This
// runs after external actors and sublevels have contributed their materials.
func applySequenceCollections(scene: *Prism.Scene, clips: *Array!{SequenceCollectionClip},
                              uses: [..] const MaterialCollectionUse, report: *ImportReport) fail
    where ends scene.animations
    where ends clips.buffer
    where ends report.issues
{
    if clips.isEmpty()
    {
        return
    }

    var byParameter: HashTable!{String, Array!{u32}}
    for ref use, index in uses
    {
        if let found = byParameter.tryFind(use.binding.key)
        {
            found.value.add(cast(u32, index))
        }
        else
        {
            var indices: Array!{u32}
            indices.add(cast(u32, index))
            byParameter[use.binding.key] = #move indices
        }
    }

    for ref pending in deref clips
    {
        let clip = ref scene.animations[pending.index]
        var driven: HashSet!{u64}
        for ref parameter in pending.parameters
        {
            try checkCancellation()
            var used = false
            if let bindings = byParameter.tryFind(parameter.key)
            {
                let first = cast(u32, clip.samplers.count)
                for index in bindings.value
                {
                    let use = ref uses[index]
                    if use.binding.components != parameter.curves.count
                    {
                        continue
                    }
                    for lane in use.binding.components
                    {
                        let slot = use.binding.first + lane
                        let key = (cast(u64, use.material) << 8) | slot
                        if not driven.contains(key)
                        {
                            driven.add(key)
                            clip.channels.add({target: use.material, path: .MaterialShaderParameter,
                                               sampler: first + lane, parameterIndex: slot})
                            used = true
                        }
                    }
                }
            }

            if used
            {
                for ref curve in parameter.curves
                {
                    clip.samplers.add(#move deref curve)
                }
            }
            else
            {
                report.add(pending.label, .Animation, .Approximate,
                           Format.toString("No imported shader parameter can take the collection curve %.", parameter.name))
            }
        }
    }

    var index = scene.animations.count
    while index
    {
        index -= 1
        if scene.animations[index].channels.isEmpty()
        {
            scene.animations.removeAtOrdered(index)
        }
    }
}
