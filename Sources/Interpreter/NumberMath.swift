import Foundation

func roundNumber(_ a: Double) -> Double {
    if a == 0 || !a.isFinite { return a }
    if a >= -0.5 && a < 0 { return -0.0 }
    let floor = a.rounded(.down)
    return a - floor >= 0.5 ? floor + 1 : floor
}

func numberPower(_ base: Double, _ exponent: Double) -> Double {
    if exponent == 0 { return 1 }
    if exponent.isNaN || base.isNaN || (abs(base) == 1 && exponent.isInfinite) { return .nan }
    if abs(exponent) == 0.5 {
        if base == 0 { return exponent > 0 ? 0 : .infinity }
        if base.isInfinite { return exponent > 0 ? .infinity : 0 }
        let root = base.squareRoot()
        return exponent > 0 ? root : 1 / root
    }
    // JSC rounds each multiplication in its integer exponentiation path.
    if exponent >= 0, exponent <= 1000, let integer = Int(exactly: exponent) {
        var power = integer
        var factor = base
        var result = 1.0
        while power > 0 {
            if power & 1 == 1 { result *= factor }
            factor *= factor
            power >>= 1
        }
        return result
    }
    return pow(base, exponent)
}

func elementaryMath(_ name: String, _ a: Double, _ b: Double) throws -> Double {
    switch name {
    case "Math.acos": return acos(a)
    case "Math.acosh": return acosh(a)
    case "Math.asin": return asin(a)
    case "Math.asinh": return asinh(a)
    case "Math.atan": return atan(a)
    case "Math.atanh": return atanh(a)
    case "Math.atan2": return atan2(a, b)
    case "Math.cbrt": return cbrt(a)
    case "Math.cos": return cos(a)
    case "Math.cosh": return cosh(a)
    case "Math.exp": return exp(a)
    case "Math.expm1": return expm1(a)
    case "Math.log": return log(a)
    case "Math.log10": return log10(a)
    case "Math.log1p": return log1p(a)
    case "Math.log2": return log2(a)
    case "Math.sin": return sin(a)
    case "Math.sinh": return sinh(a)
    case "Math.tan": return tan(a)
    case "Math.tanh": return tanh(a)
    default: throw Problem.unsupported("intrinsic " + name)
    }
}
