#global namespace Globalization
#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag

// Selects where a currency symbol is placed for a positive amount.
public enum CurrencyPositivePattern
{
    SymbolBefore              // `$1.00`.
    SymbolBeforeWithSpace     // `$ 1.00`.
    SymbolAfter               // `1.00$`.
    SymbolAfterWithSpace      // `1.00 $`.
}

// Selects how a negative currency amount is represented.
public enum CurrencyNegativePattern
{
    SignBeforeSymbol     // `-$1.00`.
    SignBeforeNumber     // `$-1.00`.
    Parentheses          // `($1.00)`.
}

// Provides culture-specific currency conventions.
public struct CurrencyFormatInfo
{
    public
    {
        symbol:          string                  = "$"                   // Currency symbol borrowed from the culture profile.
        decimalDigits:   u8                      = 2                     // Number of fractional currency digits.
        positivePattern: CurrencyPositivePattern = .SymbolBefore         // Placement used for non-negative amounts.
        negativePattern: CurrencyNegativePattern = .SignBeforeSymbol     // Placement used for negative amounts.
    }
}

public impl CurrencyFormatInfo
{
    // Returns `number` with the symbol where a positive amount has it.
    internal mtd const withSymbol(number: string)->String
    {
        var result: #returntype
        switch #complete .positivePattern
        {
        case .SymbolBefore:
            result.append(.symbol)
            result.append(number)

        case .SymbolBeforeWithSpace:
            result.append(.symbol)
            result.append(' '_u8)
            result.append(number)

        case .SymbolAfter:
            result.append(number)
            result.append(.symbol)

        case .SymbolAfterWithSpace:
            result.append(number)
            result.append(' '_u8)
            result.append(.symbol)
        }

        return result
    }

    // Formats an amount with this currency convention and the supplied numeric convention.
    mtd const format(value: f64, numberFormat: NumberFormatInfo)->String
    {
        let negative = value < 0 and not numberFormat.roundsToZero(value, .decimalDigits)
        let number   = numberFormat.format(Math.abs(value), decimals: .decimalDigits, grouped: true)

        if not negative
        {
            return .withSymbol(number)
        }

        var result: #returntype

        switch #complete .negativePattern
        {
        case .SignBeforeSymbol:
            result.append(numberFormat.negativeSign)
            result.append(.withSymbol(number))

        case .SignBeforeNumber:
            var signed: String
            signed.append(numberFormat.negativeSign)
            signed.append(number)
            result.append(.withSymbol(signed))

        case .Parentheses:
            result.append('('_u8)
            result.append(.withSymbol(number))
            result.append(')'_u8)
        }

        return result
    }
}
