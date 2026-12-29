#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

// A property of an object, with the value its curves give at one time.
struct AnimatedValue
{
    name:     string = ""
    value:    Vector3
    isVector: bool     // Whether the property holds three numbers instead of the first one.
}

// Reads the properties of one object: those its curves drive at the time being read, then those
// the file states.
struct PropertyReader
{
    #[Swag.View]
    graph:    *const ObjectGraph
    object:   u32
    animated: [..] const AnimatedValue = []
}

impl PropertyReader
{
    // Returns how property names compare. The versions of 3ds Max disagree on the case of the
    // names their shaders write.
    private func comparison(name: string)->Utf8.ComparisonType => Utf8.startsWith(name, "3dsMax|") ? .Latin1NoCase : .Latin1

    // Returns the value the curves give to `name`, or null when they leave it alone.
    private mtd const animatedValue(name: string)->maybe *const AnimatedValue
    {
        for ref entry in .animated where Utf8.compare(entry.name, name, comparison(name)) == 0
        {
            return entry
        }

        return null
    }

    // Returns the element of property `name`, or `Missing`. An empty name has none.
    private mtd const element(name: string)->u32
    {
        if not name.count
        {
            return Missing
        }

        let result = .graph.property(.object, name)
        return result == Missing and comparison(name) == .Latin1NoCase ?
               .graph.findProperty(.graph.objects[.object].properties, name, .Latin1NoCase) :
               result
    }

    mtd const isAnimated(name: string)->bool => .animatedValue(name) != null
    mtd const has(name: string)->bool        => .isAnimated(name) or .element(name) != Missing

    mtd const real(name: string, fallback: f64)->f64
    {
        if let entry = .animatedValue(name)
        {
            return entry.value.x
        }

        return .graph.document.real(.element(name), .graph.document.propertyValue(), fallback)
    }

    mtd const integer(name: string, fallback: s64)->s64
    {
        return .graph.document.integer(.element(name), .graph.document.propertyValue(), fallback)
    }

    mtd const color(name: string, fallback: Vector3)->Vector3
    {
        if let entry = .animatedValue(name)
        {
            return entry.isVector ? entry.value : {entry.value.x, entry.value.x, entry.value.x}
        }

        return .graph.vectorAt(.element(name), fallback)
    }

    // Reads the average of a color, or a single number.
    mtd const amount(name: string, fallback: f32)->f32
    {
        let property = .element(name)
        if not .isAnimated(name)
        {
            if property == Missing
            {
                return fallback
            }

            // A number may be followed by unused zeros, so the declared type tells it from a color.
            let kind = .graph.document.text(property, 1)
            if not Utf8.startsWith(kind, "Color") and not Utf8.startsWith(kind, "Vector")
            {
                return cast(f32, .real(name, fallback))
            }
        }

        let color = .color(name, {fallback, fallback, fallback})
        return (color.x + color.y + color.z) / 3
    }

    // Reads a roughness, which holds a glossiness when the property `glossy` is one.
    mtd const roughness(name, glossy: string, fallback: f32)->f32
    {
        if not .has(name)
        {
            return fallback
        }

        let value = Math.clamp(.amount(name, fallback), 0, 1)
        return .amount(glossy, 0) == 1 ? 1 - value : value
    }
}
