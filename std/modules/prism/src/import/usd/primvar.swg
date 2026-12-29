#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Math

// Which element of a primvar a face corner reads.
enum PrimvarScope: u8
{
    Constant        // One for the whole prim.
    Uniform         // One per face.
    Vertex          // One per point, following the surface when it is subdivided.
    Varying         // One per point, straight along the edges.
    FaceVarying     // One per face corner.
}

// The numbers of elements that the interpolations of a primvar call for.
struct PrimvarDomain
{
    faces:    u64
    points:   u64
    corners:  u64
    varyings: u64
}

impl PrimvarDomain
{
    mtd const elementCount(reach: PrimvarScope)->u64
    {
        switch reach
        {
        case .Constant:    return 1
        case .Uniform:     return .faces
        case .Vertex:      return .points
        case .Varying:     return .varyings
        case .FaceVarying: return .corners
        }
    }
}

// Values attached to a gprim: `width` numbers per element, optionally reached through indices.
struct Primvar
{
    values:  Array!{f32}     // Empty when the prim has no usable primvar.
    width:   u64
    reach:   PrimvarScope
    indices: Array!{u32}     // Element of each item of the domain, or empty when they are in order.
}

impl Primvar
{
    mtd const isPresent()->bool => not .values.isEmpty()

    // Returns the numbers read by corner `corner` of the mesh, of face `face` at point `point`.
    #[Swag.Inline]
    mtd const at(face, point, corner: u64)->[..] const f32
    {
        var item: u64
        switch .reach
        {
        case .Constant:    item = 0
        case .Uniform:     item = face
        case .Vertex:      item = point
        case .Varying:     item = point
        case .FaceVarying: item = corner
        }

        return .item(item)
    }

    // Returns the numbers of item `index` of the domain.
    #[Swag.Inline]
    mtd const item(index: u64)->[..] const f32
    {
        let element = .indices.isEmpty() ? index : .indices[index]
        return .values[element * .width until (element + 1) * .width]
    }

    // Reads `attribute`, whose elements have at least `minWidth` numbers. `indices` holds its
    // elements when it is indexed, and `fallback` scopes it when it gives no interpolation.
    //
    // A primvar with too few elements, or with an index beyond them, is unusable, and a renderer of
    // USD draws the prim without it: the result is then empty.
    func read(attribute: *const Property,
              indices: maybe *const Property,
              minWidth: u64,
              fallback: PrimvarScope,
              domain: PrimvarDomain,
              code: f64)->Primvar
    {
        var result: #returntype
        let value = attribute.valueAt(code)
        if value == null
        {
            return result
        }

        result.width = elementLayout(value.type).count
        if result.width < minWidth or value.bytes.isEmpty()
        {
            return result
        }

        let indexValue = indices?.valueAt(code)
        if indexValue != null and indexValue.isArray
        {
            for index in integersOf(indexValue)
            {
                if index < 0 or cast(u64, index) >= value.count()
                {
                    return result
                }

                result.indices.add(cast(u32, index))
            }
        }

        let itemCount = result.indices.isEmpty() ? value.count() : result.indices.count
        result.reach = scopeOf(attribute, fallback, itemCount, domain)
        if itemCount < domain.elementCount(result.reach)
        {
            return result
        }

        result.values = attribute.floatsAt(code)
        for ref number in result.values where not Math.isFinite(deref number)
        {
            deref number = 0
        }

        return result
    }

    // Returns the interpolation `attribute` authors, else the one that its number of items fits.
    private func scopeOf(attribute: *const Property, fallback: PrimvarScope, itemCount: u64, domain: PrimvarDomain)->PrimvarScope
    {
        if let field = findField(attribute.metadata.toSlice(), "interpolation")
        {
            switch field.text()
            {
            case "constant":    return .Constant
            case "uniform":     return .Uniform
            case "vertex":      return .Vertex
            case "varying":     return .Varying
            case "faceVarying": return .FaceVarying
            }
        }

        if itemCount <= 1 or itemCount == domain.elementCount(fallback)
        {
            return fallback
        }

        for candidate in [PrimvarScope.Vertex, PrimvarScope.FaceVarying, PrimvarScope.Uniform]
        {
            if domain.elementCount(candidate) == itemCount
            {
                return candidate
            }
        }

        return fallback
    }
}

impl SceneBuilder
{
    // Reads the primvar `name`, without its `primvars:` namespace, of the gprim being built. One it
    // lacks is inherited from its closest ancestor with a constant one.
    //
    // It keeps the values it starts with, and is listed as ignored when they change.
    mtd primvar(name: string, minWidth: u64, domain: PrimvarDomain)->Primvar
        where ends .scene.ignoredExtensions
    {
        for property in .primvarInputs(name) where property.varies()
        {
            .ignore(Format.toString("%.timeSamples", property.name))
        }

        return .primvarAt(name, minWidth, domain, .timeStart)
    }

    // Returns the attributes that give the primvar `name` to the gprim being built: its values and
    // their indices, from the closest prim that has some.
    private mtd const primvarInputs(name: string)->Array!{*const Property}
    {
        var result: #returntype
        let fullName  = Format.toString("primvars:%", name)
        let indexName = Format.toString("primvars:%:indices", name)
        for depth in .primStack.count
        {
            let owner = ref .stage.prims[.primStack[.primStack.count - 1 - depth]]
            if let values = owner.property(fullName) where not values.isRelationship
            {
                result.add(values)
                if let indices = owner.property(indexName)
                {
                    result.add(indices)
                }

                break
            }
        }

        return result
    }

    // Returns the attributes that `pointValuesAt` reads for the prim `prim`.
    mtd const pointInputs(prim: u32, name: string)->Array!{*const Property}
    {
        var result: #returntype = .primvarInputs(name)
        if let attribute = .stage.prims[prim].property(name) where result.isEmpty()
        {
            result.add(attribute)
        }

        return result
    }

    // Reads the values `name` of a point-based prim at time code `code`: a primvar, else the
    // attribute of that name, which goes with the points unless it says otherwise.
    mtd const pointValuesAt(prim: *const Prim, name: string, minWidth: u64, domain: PrimvarDomain, code: f64)->Primvar
    {
        let result = .primvarAt(name, minWidth, domain, code)
        if let attribute = prim.property(name) where not result.isPresent()
        {
            // Files often leave the interpolation out of one width for all.
            let value = attribute.valueAt(code)
            let reach = value != null and value.count() == 1 ? PrimvarScope.Constant : PrimvarScope.Vertex
            return Primvar.read(attribute, null, minWidth, reach, domain, code)
        }

        return result
    }

    // Reads the primvar `name` as `primvar` does, at time code `code`.
    mtd const primvarAt(name: string, minWidth: u64, domain: PrimvarDomain, code: f64)->Primvar
    {
        let fullName  = Format.toString("primvars:%", name)
        let indexName = Format.toString("primvars:%:indices", name)
        for depth in .primStack.count
        {
            let owner     = ref .stage.prims[.primStack[.primStack.count - 1 - depth]]
            let attribute = owner.property(fullName)
            if attribute == null or attribute.isRelationship
            {
                continue
            }

            let result = Primvar.read(attribute, owner.property(indexName), minWidth, .Constant, domain, code)
            if depth == 0 or (result.isPresent() and result.reach == .Constant)
            {
                return result
            }
        }

        return {}
    }
}
