#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// Purposes of a material binding from the preferred one to the last resort. A real-time renderer
// takes the preview look; the full one is read only when nothing else is bound.
private const BindingPurposes: [3] string = ["preview", "", "full"]

private const BindingPrefix    = "material:binding"
private const CollectionPrefix = "material:binding:collection:"

// The look of the stage without a variant.
const NoVariant = Swag.U32.Max

// Finds the material that applies to one prim of a composed stage.
struct MaterialBinding
{
    #[Swag.View]
    builder:   *const SceneBuilder
    variant:   u32 = NoVariant     // Index in `SceneBuilder.variants` of the look to read.
    ancestors: Array!{u32}         // The prim, then its ancestors up to the root, instances in the place of their prototypes.
    path:      String              // Path of the prim through those instances.
}

impl MaterialBinding
{
    // Prepares the search for `prim`: the prim being built, or a child of it that has no place in
    // `SceneBuilder.primStack`.
    func create(builder: *const SceneBuilder, prim: u32)->MaterialBinding
    {
        var result = MaterialBinding{builder: builder}
        result.ancestors = ancestorsOf(builder, prim)
        for ancestor in result.ancestors.reversed() where ancestor != 0
        {
            result.path += "/"
            result.path += builder.stage.prims[ancestor].name
        }

        return result
    }

    // Reports whether look `variant` changes something for the prim.
    mtd const isChangedBy(variant: u32)->bool
    {
        for ancestor in .ancestors where .builder.variants[variant].bindings.contains(ancestor)
        {
            return true
        }

        return false
    }

    // Returns the properties of `prim`, one of `ancestors`, that say how it looks.
    mtd const propertiesOf(prim: u32)->[..] const Property
    {
        if .variant != NoVariant
        {
            if let changed = .builder.variants[.variant].bindings.tryFind(prim)
            {
                return changed.value.toSlice()
            }
        }

        return .builder.stage.prims[prim].properties.toSlice()
    }

    // Reads `doubleSided` on the gprim: the prim itself, or the parent of a subset. The schema of
    // the gprim gives the value of one that authors none.
    mtd const isDoubleSided()->bool
    {
        for ancestor in .ancestors.toSlice()[0 until Math.min(.ancestors.count, 2_u64)]
        {
            for ref property in .propertiesOf(ancestor) where property.name == "doubleSided"
            {
                return property.value.number(0) != 0
            }
        }

        var gprim = .ancestors[0]
        if .ancestors.count > 1 and .builder.stage.prims[gprim].typeName == "GeomSubset"
        {
            gprim = .ancestors[1]
        }

        return isDoubleSidedByDefault(.builder.stage.prims[gprim].typeName)
    }

    // Returns the prim of the bound material, or `NoPrim`.
    //
    // The first purpose with a binding wins. Within it the nearest ancestor does, unless a
    // farther one is marked stronger than its descendants.
    mtd const find()->u32
    {
        for purpose in BindingPurposes
        {
            let path = .findForPurpose(purpose)
            if path.count
            {
                let prim = .builder.findPrim(path)
                return prim != NoPrim and .builder.stage.prims[prim].typeName == "Material" ? prim : NoPrim
            }
        }

        return NoPrim
    }

    // Returns the path the winning binding names, empty when the prim binds no material.
    mtd const boundPath()->string
    {
        for purpose in BindingPurposes
        {
            let path = .findForPurpose(purpose)
            if path.count
            {
                return path
            }
        }

        return ""
    }

    private mtd const findForPurpose(purpose: string)->string
    {
        var directName = String.from(BindingPrefix)
        if purpose.count
        {
            directName += ":"
            directName += purpose
        }

        var result = ""
        for ancestor in .ancestors
        {
            let properties = .propertiesOf(ancestor)

            // On one prim, the first collection that holds the path beats the direct binding.
            var bound = false
            for ref property in properties where property.isRelationship and collectionPurpose(property.name) == purpose
            {
                if result.count and not isStronger(property)
                {
                    continue
                }

                var visited: Array!{String}
                if targetAt(property, 1).count and .collectionHolds(targetAt(property, 0), ref visited)
                {
                    result = targetAt(property, 1)
                    bound  = true
                    break
                }
            }

            if bound
            {
                continue
            }

            for ref direct in properties where direct.isRelationship and direct.name == directName
            {
                let target = targetAt(direct, 0)
                if target.count and (not result.count or isStronger(direct))
                {
                    result = target
                }
            }
        }

        return result
    }

    // Reports whether the collection at `target`, such as `/World.collection:metal`, holds the
    // path. `visited` lists the collections already read, since collections can include others.
    private mtd const collectionHolds(target: string, visited: *Array!{String})->bool
        where ends visited.buffer
    {
        for known in deref visited where deref known == target
        {
            return false
        }

        visited.add(target)
        let split = splitPropertyPath(target)
        let owner = .builder.findPrim(split.prim)
        if owner == NoPrim or not Utf8.startsWith(split.property, "collection:")
        {
            return false
        }

        let prim    = ref .builder.stage.prims[owner]
        let name    = split.property
        let rule    = prim.property(Format.toString("%:expansionRule", name))
        let exact   = rule != null and rule.value.text() == "explicitOnly"
        var nearest = 0_u64
        var held    = false
        if let includeRoot = prim.property(Format.toString("%:includeRoot", name)) where includeRoot.value.number(0) != 0
        {
            held = not exact
        }

        if let includes = prim.property(Format.toString("%:includes", name))
        {
            for include in authoredTargets(includes)
            {
                if include.indexOf(".collection:") != Swag.U64.Max
                {
                    if .collectionHolds(include.toString(), visited)
                    {
                        held = true
                    }
                }
                else if exact ? .path == include.toString() : isAtOrUnder(.path, include.toString())
                {
                    held    = true
                    nearest = Math.max(nearest, include.count)
                }
            }
        }

        if not held
        {
            return false
        }

        if let excludes = prim.property(Format.toString("%:excludes", name))
        {
            for exclude in authoredTargets(excludes) where isAtOrUnder(.path, exclude.toString()) and exclude.count >= nearest
            {
                return false
            }
        }

        return true
    }
}

// Returns `prim` then its ancestors up to the root, instances in the place of their prototypes.
// That holds for an instance that shares the geometry of its prototype too.
func ancestorsOf(builder: *const SceneBuilder, prim: u32)->Array!{u32}
{
    var result: #returntype
    var current = prim
    while current != NoPrim
    {
        for built, index in builder.primStack where built == current or builder.stage.prims[built].prototype == current
        {
            for step in index + 1
            {
                result.add(builder.primStack[index - step])
            }

            return result
        }

        result.add(current)
        current = builder.stage.prims[current].parent
    }

    return result
}

// Returns the `doubleSided` of a gprim of the schema `typeName` that authors none.
func isDoubleSidedByDefault(typeName: string)->bool => typeName == "Plane"

// Reports whether a property of the prim binds a material by a collection.
func bindsCollection(properties: [..] const Property)->bool
{
    for ref property in properties where Utf8.startsWith(property.name, CollectionPrefix)
    {
        return true
    }

    return false
}

// Splits `/World/Paint.outputs:surface` into the path of the prim and the name of the property.
func splitPropertyPath(path: string)->struct { prim: string, property: string }
{
    let dot = Utf8.indexOf(path, '.')
    if dot == Swag.U64.Max
    {
        return {path, ""}
    }

    return {path[0 until dot], path[dot + 1 to]}
}

// Returns the targets of a relationship, or the connections of an attribute, in order.
func authoredTargets(property: *const Property)->Array!{String}
{
    let list = ref property.targets
    if list.isExplicit
    {
        return list.explicit
    }

    var result: #returntype
    result.add(list.prepended.toSlice())
    result.add(list.added.toSlice())
    result.add(list.appended.toSlice())
    return result
}

// Returns target `index` of `property`, empty when it has fewer.
func targetAt(property: *const Property, index: u64)->string
{
    let list = ref property.targets
    if list.isExplicit
    {
        return index < list.explicit.count ? list.explicit[index].toString() : ""
    }

    var position = index
    for part in [ref list.prepended, ref list.added, ref list.appended]
    {
        if position < part.count
        {
            return (deref part)[position].toString()
        }

        position -= part.count
    }

    return ""
}

// Reports whether `path` is the prim `ancestor` or one of its descendants.
private func isAtOrUnder(path, ancestor: string)->bool
{
    if ancestor == "/"
    {
        return true
    }

    return Utf8.startsWith(path, ancestor) and (path.count == ancestor.count or path[ancestor.count] == '/')
}

private func isStronger(property: *const Property)->bool
{
    let strength = findField(property.metadata.toSlice(), "bindMaterialAs")
    return strength != null and strength.text() == "strongerThanDescendants"
}

// Returns the purpose of a collection binding, empty for all of them, or `none` for any other
// property. The name is `material:binding:collection:<name>`, with the purpose before the name.
private func collectionPurpose(name: string)->string
{
    if not Utf8.startsWith(name, CollectionPrefix)
    {
        return "none"
    }

    let tail  = name[CollectionPrefix.count to]
    let colon = Utf8.indexOf(tail, ':')
    return colon == Swag.U64.Max ? "" : tail[0 until colon]
}
