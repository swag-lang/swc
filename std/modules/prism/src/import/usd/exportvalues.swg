#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Builders for the values and properties the USD exporter authors.

func scalarValue!{T}(type: ValueType, element: T)->Value
{
    let elements: [1] T = [element]
    return Value.ofElements!{T}(type, elements, isArray: false)
}

func arrayValue!{T}(type: ValueType, elements: [..] const T)->Value
{
    return Value.ofElements!{T}(type, elements, isArray: true)
}

func tokensValue(tokens: [..] const String)->Value
{
    var result: #returntype
    result.type    = .Token
    result.isArray = true
    result.strings.add(tokens)
    return result
}

func vector3dValue(vector: Vector3)->Value
{
    let elements: [3] f64 = [vector.x, vector.y, vector.z]
    return Value.ofElements!{f64}(.Vec3d, elements, isArray: false)
}

// Holds the rows of `matrices` one after the other: USD multiplies row vectors, like [[Core.Math]].
func matricesValue(matrices: [..] const Matrix4x4, isArray: bool)->Value
{
    var elements: Array!{f64}
    elements.reserve(matrices.count * 16)
    for ref matrix in matrices
    {
        for row in 4
        {
            for column in 4
            {
                elements.add(cast(f64, matrix.m[row, column]))
            }
        }
    }

    return Value.ofElements!{f64}(.Matrix4d, elements.toSlice(), isArray)
}

// Holds the three components of every vector as half floats, the only precision some schemas take.
func halfVectorsValue(vectors: [..] const Vector3)->Value
{
    var elements: Array!{u16}
    elements.reserve(vectors.count * 3)
    for vector in vectors
    {
        elements.add(floatToHalf(vector.x))
        elements.add(floatToHalf(vector.y))
        elements.add(floatToHalf(vector.z))
    }

    return Value.ofElements!{u16}(.Vec3h, elements.toSlice(), isArray: true)
}

func boundsValue(bounds: Bounds)->Value
{
    let corners: [2] Vector3 = [bounds.min, bounds.max]
    return arrayValue!{Vector3}(.Vec3f, corners)
}

impl Prim
{
    // Appends an attribute and returns it, valid until the next property is added.
    #[Swag.Discardable]
    mtd author(name, typeName: string, value: #fwd Value)->*Property
        where ends .properties
    {
        var property: Property
        property.name     = name
        property.typeName = typeName
        property.value    = #fwd value
        .properties.add(#move property)
        return .properties.backPtr()
    }

    mtd authorToken(name, token: string, uniform = false)
        where ends .properties
    {
        .author(name, "token", Value.ofToken(token)).uniform = uniform
    }

    // Appends an attribute without value that takes the one of `source`, an attribute path.
    mtd connect(name, typeName: string, source: string)
        where ends .properties
    {
        let property = .author(name, typeName, Value{})
        property.targets.isExplicit = true
        property.targets.explicit.add(source)
    }

    mtd authorRelationship(name: string, targets: [..] const String)
        where ends .properties
    {
        var property: Property
        property.name               = name
        property.isRelationship     = true
        property.uniform            = true
        property.targets.isExplicit = true
        property.targets.explicit.add(targets)
        .properties.add(#move property)
    }

    // Applies the API schema `name`, once.
    mtd applySchema(name: string)
        where ends .apiSchemas.prepended
    {
        for applied in .apiSchemas.prepended where deref applied == name
        {
            return
        }

        .apiSchemas.prepended.add(name)
    }
}

impl Property
{
    mtd addMetadata(name: string, value: Value)
        where ends .metadata
    {
        .metadata.add(Field{name, value})
    }
}
