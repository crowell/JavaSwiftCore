private let dateComponents = ["weekday", "era", "year", "month", "day", "dayPeriod", "hour", "minute", "second", "fractionalSecondDigits", "timeZoneName"]

extension JavaScriptRealm {
    func configureDateTime(_ service: IntlService, options o: IntlOptions, requested: LocaleIdentifier,
                           tag: inout LocaleIdentifier, defaults: String, dateZone: String? = nil) throws {
        _ = try o.text("localeMatcher", choices: ["lookup", "best fit"])
        let calendarOption = try o.text("calendar")?.lowercased()
        if let key = calendarOption { try validateUnicodeType(key, option:"calendar") }
        let numberOption = try o.text("numberingSystem")?.lowercased()
        if let key = numberOption { try validateUnicodeType(key, option:"numberingSystem") }
        let hour12 = try o.get("hour12")
        let hourCycle = try o.text("hourCycle", choices: ["h11","h12","h23","h24"], either:false)
        let ca = [calendarOption, requested.keywords["ca"]].compactMap { $0 }.map { LocaleIdentifier.keyword("ca", $0) }
        let calendars = HostDateFormat.supportedCalendars
        let calendar = ca.first(where: calendars.contains)
            ?? LocaleIdentifier.list(LocaleData.calendars[tag.maximized().region ?? "001"]).first ?? "gregory"
        let system = [numberOption, requested.keywords["nu"]].compactMap { $0 }.first { LocaleData.digits[$0] != nil } ?? HostText.numberingSystem(tag.base)
        if requested.keywords["ca"] == calendar { tag.keywords["ca"] = calendar }
        if requested.keywords["nu"] == system { tag.keywords["nu"] = system }
        let hc = requested.keywords["hc"].flatMap { ["h11","h12","h23","h24"].contains($0) ? $0 : nil }
        let defaultCycle = HostText.hourCycle(tag.base)
        let cycle = hour12.same(.undefined) ? hourCycle ?? hc ?? defaultCycle :
            hour12.booleanValue(in:self) ? (defaultCycle == "h11" || defaultCycle == "h23" && tag.language == "ja" ? "h11" : "h12") : (defaultCycle == "h24" ? "h24" : "h23")
        if hour12.same(.undefined), hc == cycle { tag.keywords["hc"] = cycle }
        let requestedZone = try o.text("timeZone")
        if dateZone != nil && requestedZone != nil { throw typeError("ZonedDateTime.toLocaleString does not accept a timeZone option; the ZonedDateTime's time zone is used") }
        let zone = try HostDateFormat.zone(dateZone ?? requestedZone)
        service.put("calendar", calendar); service.put("numberingSystem", system); service.put("timeZone", zone)
        let names = ["narrow", "short", "long"], digits = ["2-digit", "numeric"], styles = ["full","long","medium","short"]
        var fields: [String:String] = [:]
        for key in dateComponents {
            switch key {
            case "fractionalSecondDigits":
                let v = try o.get(key)
                if !v.same(.undefined) { fields[key] = try String(o.integer(v, from: 1, to: 3, fallback: 1,name:key)) }
            case "weekday","era","dayPeriod": fields[key] = try o.text(key, choices: names, either:false)
            case "month": fields[key] = try o.text(key, choices: digits + names, either:false)
            case "timeZoneName": fields[key] = try o.text(key, choices: ["short","long","shortOffset","longOffset","shortGeneric","longGeneric"], either:false)
            default: fields[key] = try o.text(key, choices: digits, either:false)
            }
        }
        _ = try o.text("formatMatcher", choices: ["basic","best fit"])
        let dateStyle = try o.text("dateStyle", choices: styles, either:false), timeStyle = try o.text("timeStyle", choices: styles, either:false)
        service.temporalFormatOptions = TemporalFormatOptions(locale:tag.base,calendar:calendar,system:system,zone:zone,cycle:cycle,
                                                            fields:fields,dateStyle:dateStyle,timeStyle:timeStyle)
        let wallTime = defaults == "plainTime"
        let partialFields = defaults == "monthDay" ? ["month","day"] : defaults == "yearMonth" ? ["year","month"] : []
        let wallDate = defaults == "civilDate" || !partialFields.isEmpty
        let wallDateTime = defaults == "civilDateTime"
        if wallDate, timeStyle != nil { throw typeError("timeStyle is specified while formatting date is requested") }
        if wallTime, dateStyle != nil { throw typeError("dateStyle is specified while formatting time is requested") }
        if dateStyle != nil || timeStyle != nil {
            guard fields.isEmpty else { throw typeError("dateStyle and timeStyle may not be used with other DateTimeFormat options") }
            guard !(defaults == "onlyDate" && timeStyle != nil || defaults == "onlyTime" && dateStyle != nil) else { throw Problem.js("TypeError") }
        } else {
            let dateFields = ["weekday","year","month","day"], timeFields = ["dayPeriod","hour","minute","second","fractionalSecondDigits"]
            let required = defaults == "onlyDate" || wallDate ? dateFields : defaults == "onlyTime" || wallTime ? timeFields : dateFields + timeFields
            if !required.contains(where: { fields[$0] != nil }) {
                if dateZone != nil && fields["timeZoneName"] == nil { fields["timeZoneName"] = "short" }
                if defaults != "onlyTime" && !wallTime { for key in (partialFields.isEmpty ? ["year","month","day"] : partialFields) { fields[key] = "numeric" } }
                if defaults == "onlyTime" || defaults == "all" || wallDateTime || wallTime || dateZone != nil { for key in ["hour","minute","second"] { fields[key] = "numeric" } }
            }
        }
        // PlainTime has no time zone. Use UTC as the formatter's coordinate
        // system and omit zone names from long time styles.
        let formatStyle = wallTime && (timeStyle == "long" || timeStyle == "full") ? "medium" : timeStyle
        let actual = HostDateFormat(locale: tag.base, calendar: calendar, system: system, zone: wallTime || wallDateTime || wallDate ? "UTC" : zone, cycle: cycle,
                                    fields: fields, dateStyle: dateStyle, timeStyle: formatStyle)
        service.hostDate = actual
        if actual.fieldWidths["hour"] != nil {
            service.put("hourCycle", cycle); service.put("hour12", .bool(cycle == "h11" || cycle == "h12"))
        }
        if let dateStyle { service.put("dateStyle", dateStyle) }
        if let timeStyle { service.put("timeStyle", timeStyle) }
        if timeStyle == nil && dateStyle == nil {
            for key in dateComponents {
                if key == "fractionalSecondDigits", let raw = actual.fieldWidths["fractionalSecond"], let n = Double(raw) { service.put(key,.number(n)) }
                else if let val = actual.fieldWidths[key] { service.put(key,val) }
            }
        }
    }

    func dateOutput(_ service: IntlService, start: Value, end: Value?, parts: Bool) throws -> Value {
        guard let base = service.hostDate else { throw InterpreterFault.invalidProgram }
        if let end, start.same(.undefined) || end.same(.undefined) { throw typeError("startDate or endDate is undefined") }
        let first = objectID(start).flatMap { heap[$0].temporal?.value }
        let last = end.flatMap(objectID).flatMap { heap[$0].temporal?.value }
        // ToDateTimeFormattable converts ordinary arguments before comparing
        // the kinds of the range endpoints. These conversions can run JS.
        let leftInput = try end != nil && first?.formatKind == nil ? Value.number(numberValue(start)) : start
        let rightInput = try end.map { try last?.formatKind == nil ? Value.number(numberValue($0)) : $0 }
        if end != nil && first?.formatKind != last?.formatKind { throw typeError("formatRange requires both arguments to be the same Temporal type") }
        let a = try dateFormatValue(leftInput,temporal:first,service:service)
        let formatter: HostDateFormat
        if let kind = first?.formatKind {
            if let existing = service.temporalFormats[kind] { formatter = existing }
            else {
                guard let chosen = service.temporalFormatOptions?.formatter(for:kind,base:base) else {
                    throw typeError("DateTimeFormat has no fields applicable to this Temporal type")
                }
                service.temporalFormats[kind] = chosen
                formatter = chosen
            }
        } else { formatter = base }
        let b = try rightInput.map { try dateFormatValue($0,temporal:last,service:service) }
        guard first?.formatKind != nil || abs(a) <= JSCalendar.limit && (b.map({ abs($0) <= JSCalendar.limit }) ?? true) else { throw Problem.js("RangeError") }
        let left = formatter.parts(at: a.rounded(.towardZero))
        if let b {
            let right = formatter.parts(at: b.rounded(.towardZero))
            let range = formatter.interval(from: a.rounded(.towardZero), to: b.rounded(.towardZero), left: left, right: right)
            return parts ? intlParts(range.map(\.0), sources: range.map(\.1)) : .string(Units(range.flatMap { $0.0.value }))
        }
        return parts ? intlParts(left) : .string(Units(left.flatMap(\.value)))
    }
}
