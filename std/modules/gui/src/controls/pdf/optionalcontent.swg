#global namespace Pdf

using Core

impl PdfParser
{
    // Resolves the default screen configuration once for the reader, including both overrides.
    mtd readOptionalContent()
        where ends .nodes
    {
        if .optionalContentRead
        {
            return
        }

        .optionalContentRead = true
        let properties = .dict(.catalogId, "OCProperties")
        if properties == InvalidNode
        {
            return
        }

        .hasOptionalContent = true
        let config = .dict(properties, "D")
        .optionalContentBaseVisible = .name(.dict(config, "BaseState")) != "OFF"
        .readOptionalContentOverrides(.dict(config, "ON"), true)
        .readOptionalContentOverrides(.dict(config, "OFF"), false)
    }

    private mtd readOptionalContentOverrides(list: u32, visible: bool)
    {
        if list == InvalidNode or .nodes[list].kind != .Array
        {
            return
        }

        for item in .nodes[list].values
        {
            let group = .resolve(item)
            if group != InvalidNode
            {
                .optionalContentOverrides[group] = visible
            }
        }
    }

    private mtd isOptionalContentGroupVisible(group: u32)->bool
    {
        if let configured = .optionalContentOverrides.tryFind(group)
        {
            return configured.value
        }

        return .optionalContentBaseVisible
    }

    // Unknown or absent memberships leave the mark visible. A recognized OCG or OCMD uses
    // the same default state for painting, text extraction and the layer inventory.
    mtd isOptionalContentVisible(node: u32)->bool
        where ends .nodes
    {
        if not .hasOptionalContent or node == InvalidNode
        {
            return true
        }

        let kind = .name(.dict(node, "Type"))
        if kind == "OCG"
        {
            return .isOptionalContentGroupVisible(node)
        }

        if kind != "OCMD" or .dict(node, "VE") != InvalidNode
        {
            return true
        }

        let groups = .dict(node, "OCGs")
        if groups == InvalidNode
        {
            return true
        }

        var anyOn:  bool
        var anyOff: bool
        if .nodes[groups].kind == .Array
        {
            for entry in .nodes[groups].values
            {
                let group = .resolve(entry)
                if .name(.dict(group, "Type")) != "OCG"
                {
                    continue
                }

                if .isOptionalContentGroupVisible(group)
                {
                    anyOn = true
                }
                else
                {
                    anyOff = true
                }
            }
        }
        else if .name(.dict(groups, "Type")) == "OCG"
        {
            anyOn  = .isOptionalContentGroupVisible(groups)
            anyOff = not anyOn
        }

        if not anyOn and not anyOff
        {
            return true
        }

        switch .name(.dict(node, "P"))
        {
        case "AllOn":  return not anyOff
        case "AnyOff": return anyOff
        case "AllOff": return not anyOn
        default:       return anyOn
        }
    }
}
