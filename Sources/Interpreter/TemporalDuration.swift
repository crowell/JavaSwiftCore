extension JavaScriptRealm {
    func durationInteger(_ value: Value) throws -> Double {
        let n = try numberValue(value)
        guard n.isFinite, n.rounded(.towardZero) == n else { throw rangeError("Temporal.Duration properties must be integers") }
        return n + 0
    }

    func durationNanoseconds(_ fields: [Double]) throws -> BigInteger {
        var total = BigInteger.zero
        for i in 3..<10 where fields[i] != 0 {
            total = try total.adding(BigInteger.from(fields[i]).times(BigInteger.from(TemporalScale.factors[i])))
        }
        return total
    }

    func validateDuration(_ fields: [Double]) throws {
        let sign = (fields.first { $0 != 0 } ?? 0) < 0
        guard fields.allSatisfy({ $0.isFinite && ($0 == 0 || ($0 < 0) == sign) }) else {
            throw rangeError("Temporal.Duration properties must be finite and of consistent sign")
        }
        let limit = try BigInteger.from(9_007_199_254_740_992).times(TemporalScale.second)
        guard fields.prefix(3).allSatisfy({ abs($0) < 4_294_967_296 }),
              try durationNanoseconds(fields).magnitude < limit else { throw rangeError("Temporal.Duration is outside of supported range") }
    }

    func balanceDuration(_ n: BigInteger, from first: Int) throws -> [Double] {
        var rest = n, out = [Double](repeating:0,count:10)
        for i in first..<10 {
            let (q,r) = try rest.divided(BigInteger.from(TemporalScale.factors[i]))
            out[i] = TemporalScale.number(q)
            rest = r
        }
        return out
    }

    func durationInput(_ value: Value, over base: [Double]? = nil) throws -> [Double] {
        var fields = base ?? [Double](repeating:0,count:10)
        if let id = objectID(value) {
            if base == nil, case .duration(let record) = heap[id].temporal?.value { return record }
            var any = false
            for i in [3,4,8,7,5,1,9,6,2,0] {
                let v = try property(value,Units(TemporalScale.fields[i].utf16))
                if !v.same(.undefined) { fields[i] = try durationInteger(v); any = true }
            }
            guard any else { throw typeError("Object must contain at least one Temporal.Duration property") }
        } else if case .string(let text) = value, base == nil {
            guard let parts = try parseDuration(text) else { throw rangeError("Invalid Temporal.Duration string") }
            fields = parts
        } else { throw typeError("Temporal.Duration requires an object or a string") }
        try validateDuration(fields)
        return fields
    }

    private func parseDuration(_ text: Units) throws -> [Double]? {
        var i = 0
        func eat(_ c: UInt16) -> Bool {
            guard i < text.count, text[i] == c else { return false }
            i += 1
            return true
        }
        let minus = eat(45)
        if !minus { _ = eat(43) }
        guard eat(80) || eat(112) else { return nil }
        var fields = [Double](repeating:0,count:10), last = -1, timed = false
        while i < text.count {
            if eat(84) || eat(116) {
                guard !timed, i < text.count else { return nil }
                timed = true
            }
            let start = i
            while i < text.count && (48...57).contains(text[i]) { i += 1 }
            guard i > start, let n = Double(String(decoding:text[start..<i],as:UTF16.self)), n.isFinite else { return nil }
            var fraction = 0, digits = 0
            if eat(44) || eat(46) {
                while i < text.count && (48...57).contains(text[i]) {
                    guard digits < 9 else { return nil }
                    fraction = fraction * 10 + Int(text[i]-48); i += 1; digits += 1
                }
                guard digits > 0 else { return nil }
            }
            guard i < text.count else { return nil }
            let unit = text[i] | 32
            let index: Int
            if timed {
                switch unit { case 104: index = 4; case 109: index = 5; case 115: index = 6; default: return nil }
            } else {
                switch unit { case 121: index = 0; case 109: index = 1; case 119: index = 2; case 100: index = 3; default: return nil }
            }
            i += 1
            guard index > last else { return nil }
            last = index; fields[index] = n
            if digits > 0 {
                guard timed, i == text.count else { return nil }
                for _ in digits..<9 { fraction *= 10 }
                let nanos = try BigInteger.from(Double(fraction)).times(BigInteger.from(TemporalScale.factors[index] / 1e9))
                let parts = try balanceDuration(nanos,from:index+1)
                for k in (index+1)..<10 { fields[k] = parts[k] }
            }
        }
        guard last >= 0 else { return nil }
        return minus ? fields.map { $0 == 0 ? 0 : -$0 } : fields
    }

    private func durationText(_ original: [Double], options: Value) throws -> String {
        let obj = try temporalOptions(options)
        let (digits,_,quantum,mode) = try temporalPrecision(obj,minimum:6)
        var f = original
        if quantum > 1 {
            let first = min(6,original[3...].firstIndex { $0 != 0 } ?? 6)
            let ns = try roundNanoseconds(durationNanoseconds(original),quantum:quantum,mode:mode,signed:true)
            let balanced = try balanceDuration(ns,from:first)
            for i in 3..<10 { f[i] = balanced[i] }
            try validateDuration(f)
        }
        let neg = f.contains { $0 < 0 }
        let absolute = f.map(abs)
        var s = neg ? "-P" : "P", time = ""
        for (i,letter) in ["Y","M","W","D","H","M"].enumerated() where absolute[i] != 0 {
            let part = try BigInteger.from(absolute[i]).string() + letter
            if i < 4 { s += part } else { time += part }
        }
        let ns = try (6..<10).reduce(BigInteger.zero) { sum,i in
            try sum.adding(BigInteger.from(absolute[i]).times(BigInteger.from(TemporalScale.factors[i])))
        }
        let (seconds,rem) = try ns.divided(TemporalScale.second)
        if !ns.isZero || (s == "P" && time.isEmpty) || digits != nil {
            var part = seconds.string()
            if !rem.isZero || (digits ?? 0) > 0 {
                var fraction = String(Int(TemporalScale.number(rem)) + 1_000_000_000).dropFirst()
                if let digits { fraction = fraction.prefix(digits) }
                else { while fraction.last == "0" { fraction = fraction.dropLast() } }
                if !fraction.isEmpty { part += "." + fraction }
            }
            time += part + "S"
        }
        return time.isEmpty ? s : s + "T" + time
    }

    func durationMethod(_ method: String, fields: [Double], argument: Value) throws -> Value {
        if method.hasPrefix("get ") {
            let key = String(method.dropFirst(4))
            let first = fields.first { $0 != 0 } ?? 0
            if key == "sign" { return .number(first < 0 ? -1 : first > 0 ? 1 : 0) }
            if key == "blank" { return .bool(first == 0) }
            if let i = TemporalScale.fields.firstIndex(of:key) { return .number(fields[i]) }
        }
        let result: [Double]
        switch method {
        case "with": result = try durationInput(argument,over:fields)
        case "abs": result = fields.map(abs)
        case "negated": result = fields.map { $0 == 0 ? 0 : -$0 }
        case "add","subtract":
            let other = try durationInput(argument)
            let first = min(fields.firstIndex { $0 != 0 } ?? 9, other.firstIndex { $0 != 0 } ?? 9)
            guard first >= 3 else { throw rangeError("Calendar units require a relativeTo option") }
            let delta = try durationNanoseconds(other)
            result = try balanceDuration(durationNanoseconds(fields).adding(method == "add" ? delta : delta.negated),from:first)
            try validateDuration(result)
        case "round","total": return try roundOrTotalDuration(fields,options:argument,total:method == "total")
        case "toJSON","toString": return try .string(Units(durationText(fields,options:method == "toJSON" ? .undefined : argument).utf16))
        default: throw InterpreterFault.invalidProgram
        }
        return temporalObject(.duration(result),prototype:prototypes["Temporal.Duration"])
    }
}
