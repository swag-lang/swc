#global #[Swag.StrictSafety]
#global namespace Usd

using Core

// Material variants one stage can offer: each is a composition of its own.
const MaxMaterialVariants = 256_u64

// Metadata where the exporter keeps the names that are not valid for a USD variant: the entry of
// each variant in `customData["prism"]["variantNames"]`.
const VariantNamesOwner = "prism"
const VariantNamesField = "variantNames"

// One variant of the sets that choose materials and nothing else.
struct VariantChoice
{
    variantSet: String
    variant:    String
    name:       String     // Name it had before it was exported, or `variant`.
    isDefault:  bool       // Whether it is named `default` and selected: the look without a variant.
}

// The look of a composed stage under one material variant.
struct MaterialVariant
{
    name:     String
    bindings: HashTable!{u32, Array!{Property}}     // Material properties of the prims of the stage where they differ from its own.
}

// What the variants of a set change.
struct VariantChanges
{
    bindsMaterials: bool
    changesOther:   bool
}

// Reports whether `name` is a property that says how a prim looks, and that a material variant can
// change.
func isMaterialProperty(name: string)->bool => Utf8.startsWith(name, "material:binding") or name == "doubleSided"

// Completes `changes` with what the content `prim` of a variant changes.
func readVariantChanges(layer: *const Layer, prim: u32, changes: *VariantChanges)
{
    let element = ref layer.prims[prim]
    if element.specifier != .Over or
       not element.typeName.isEmpty() or
       not element.references.isEmpty() or
       not element.payloads.isEmpty() or
       not element.inherits.isEmpty() or
       not element.specializes.isEmpty() or
       not element.variantSets.isEmpty() or
       not element.variantSelections.isEmpty() or
       element.field("active") or
       element.field("instanceable")
    {
        changes.changesOther = true
        return
    }

    for ref property in element.properties
    {
        if not isMaterialProperty(property.name)
        {
            changes.changesOther = true
            return
        }

        changes.bindsMaterials = changes.bindsMaterials or property.isRelationship
    }

    for child in element.children where not changes.changesOther
    {
        readVariantChanges(layer, child, changes)
    }
}

// Returns the name that the metadata of `prim`, which has the variant set, gives to `variant`.
func variantDisplayName(prim: *const Prim, variant: string)->String
{
    var fields = prim.field("customData")
    for name in [VariantNamesOwner, VariantNamesField, variant]
    {
        var found: maybe *const Value
        if fields
        {
            for ref entry in fields.entries where entry.name == name
            {
                found = ref entry.value
            }
        }

        fields = found
    }

    return fields and fields.text().count ? String.from(fields.text()) : String.from(variant)
}

// The place of an instance of one composition in another one, where it is not an instance of the
// same prim.
private struct InstanceStep
{
    prototype: String     // Path in the first composition.
    instance:  String     // Path in the second one.
    outer:     u32        // Step of the instance around it, or `NoPrim`.
}

// Returns the material properties of `other` that differ from those of `stage`, by prim of `stage`.
//
// Both are compositions of one document that choose different materials, so they hold the same
// prims. Only their instances can share others: those that looked different can now look the same.
func changedBindings(stage, other: *const Layer)->HashTable!{u32, Array!{Property}}
{
    var result: #returntype
    var twins:  Array!{u32}
    var steps:  Array!{u32}
    var chain:  Array!{InstanceStep}
    twins.resize(stage.prims.count)
    twins.fill(NoPrim)
    steps.resize(stage.prims.count)
    steps.fill(NoPrim)
    twins[0] = 0
    for ref prim, index in stage.prims
    {
        let twin = twins[index]
        if twin == NoPrim
        {
            continue
        }

        let properties = translatedProperties(other.prims[twin], chain.toSlice(), steps[index])
        if not isSameLook(prim, properties.toSlice())
        {
            result.add(cast(u32, index), properties)
        }

        if prim.children.isEmpty()
        {
            continue
        }

        let prototype = other.prims[twin].prototype
        var step      = steps[index]
        if prototype != NoPrim
        {
            chain.add(InstanceStep{other.pathOf(prototype), stage.pathOf(cast(u32, index)), step})
            step = cast(u32, chain.count - 1)
        }

        let children = ref other.prims[prototype == NoPrim ? twin : prototype].children
        for child, position in prim.children where position < children.count
        {
            if other.prims[children[position]].name == stage.prims[child].name
            {
                twins[child] = children[position]
                steps[child] = step
            }
        }
    }

    return result
}

// Returns the material properties of `prim`, with their targets outside the prototypes of `chain`.
private func translatedProperties(prim: Prim, chain: [..] const InstanceStep, step: u32)->Array!{Property}
{
    var result: #returntype
    for ref property in prim.properties where isMaterialProperty(property.name)
    {
        var translated = deref property
        for ref target in translated.targets.explicit
        {
            var current = step
            while current != NoPrim
            {
                let from = ref chain[current].prototype
                if target.startsWith(deref from) and (target.count == from.count or target[from.count] == '/' or target[from.count] == '.')
                {
                    deref target = String.join(chain[current].instance, target.toString()[from.count to])
                    break
                }

                current = chain[current].outer
            }
        }

        result.add(#move translated)
    }

    return result
}

private func hasSameTargets(a, b: *const Property)->bool
{
    if a.targets.explicit.count != b.targets.explicit.count
    {
        return false
    }

    for ref target, index in a.targets.explicit where target != b.targets.explicit[index]
    {
        return false
    }

    return true
}

private func isSameLook(prim: Prim, properties: [..] const Property)->bool
{
    var count = 0_u64
    for ref property in prim.properties where isMaterialProperty(property.name)
    {
        count += 1
    }

    if count != properties.count
    {
        return false
    }

    for ref property in properties
    {
        let known = prim.property(property.name)
        if not known or
           not hasSameTargets(known, property) or
           known.value.number(0) != property.value.number(0)
        {
            return false
        }

        let strength      = findField(property.metadata.toSlice(), "bindMaterialAs")
        let knownStrength = findField(known.metadata.toSlice(), "bindMaterialAs")
        if (strength ? strength.text() : "") != (knownStrength ? knownStrength.text() : "")
        {
            return false
        }
    }

    return true
}
