enum TemporalFormatKind {
    case instant, date, dateTime, time, monthDay, yearMonth, zoned
}

extension TemporalValue {
    var formatKind: TemporalFormatKind? {
        switch self {
        case .duration: return nil
        case .instant: return .instant
        case .zoned: return .zoned
        case .plainTime: return .time
        case .civil(_,let dateOnly): return dateOnly ? .date : .dateTime
        case .partial(_,let monthDay): return monthDay ? .monthDay : .yearMonth
        }
    }
}

// Preserve the explicitly requested options independently of numeric Date defaults.
// A single Intl formatter can accept several different Temporal types.
struct TemporalFormatOptions {
    let locale: String, calendar: String, system: String, zone: String, cycle: String
    let fields: [String:String]
    let dateStyle: String?, timeStyle: String?

    func formatter(for kind: TemporalFormatKind, base: HostDateFormat) -> HostDateFormat? {
        let date = ["year","month","day"], clock = ["hour","minute","second"]
        let times = clock + ["dayPeriod","fractionalSecondDigits"]
        let dates = date + ["weekday"]
        let required: [String], defaults: [String]
        switch kind {
        case .instant,.dateTime: required = dates + times; defaults = date + clock
        case .date: required = dates; defaults = date
        case .time: required = times; defaults = clock
        case .monthDay: required = ["month","day"]; defaults = required
        case .yearMonth: required = ["year","month"]; defaults = required
        case .zoned: return nil
        }
        var selected: [String:String]
        let allowed = required + (kind == .time || kind == .monthDay ? [] : ["era"])
        if dateStyle != nil || timeStyle != nil {
            if kind == .instant { return base }
            if kind == .time && timeStyle == nil || [.date,.yearMonth,.monthDay].contains(kind) && dateStyle == nil {
                return nil
            }
            // PlainTime has no date or zone. Preserve the locale's ordinary
            // AM/PM field when dropping the zone from a full or long style.
            if (kind == .time || kind == .dateTime), let timeStyle, kind == .time || dateStyle == nil {
                let style = ["long","full"].contains(timeStyle) ? "medium" : timeStyle
                return HostDateFormat(locale:locale,calendar:calendar,system:system,zone:"UTC",cycle:cycle,
                                      fields:[:],dateStyle:nil,timeStyle:style)
            }
            if base.fieldWidths.keys.allSatisfy(allowed.contains) {
                return HostDateFormat(locale:locale,calendar:calendar,system:system,zone:"UTC",cycle:cycle,
                                      fields:[:],dateStyle:dateStyle,timeStyle:timeStyle)
            }
            selected = base.fieldWidths.filter { allowed.contains($0.key) }
        } else {
            let anyPresent = (dates + times).contains { fields[$0] != nil }
            if kind == .instant && anyPresent { return base }
            selected = kind == .instant ? fields : fields.filter { allowed.contains($0.key) }
            if !required.contains(where:{ fields[$0] != nil }) {
                guard !anyPresent || kind == .instant else { return nil }
                for key in defaults { selected[key] = "numeric" }
            }
        }
        return HostDateFormat(locale:locale,calendar:calendar,system:system,zone:kind == .instant ? zone : "UTC",
                              cycle:cycle,fields:selected,dateStyle:nil,timeStyle:nil)
    }
}

extension JavaScriptRealm {
    func validateFormatCalendar(_ calendar: String, service: IntlService, isoAllowed: Bool) throws {
        guard calendar == service.string("calendar") || isoAllowed && calendar == "iso8601" else {
            throw rangeError("Temporal object's calendar does not match DateTimeFormat calendar")
        }
    }

    func dateFormatValue(_ value: Value, temporal: TemporalValue?, service: IntlService) throws -> Double {
        switch temporal {
        case .civil(let date,let dateOnly):
            try validateFormatCalendar(date.calendar,service:service,isoAllowed:true)
            return date.milliseconds + (dateOnly ? JSCalendar.day/2 : 0)
        case .partial(let date,_):
            try validateFormatCalendar(date.calendar,service:service,isoAllowed:false)
            return date.milliseconds + JSCalendar.day/2
        case .plainTime(let time): return Double(time / 1_000_000)
        case .instant(let instant):
            let (ms,_) = try TemporalScale.split(instant,by:TemporalScale.millisecond)
            return TemporalScale.number(ms)
        case .zoned:
            throw typeError("Temporal.ZonedDateTime is not supported in Intl.DateTimeFormat; use toLocaleString() or convert to PlainDateTime first")
        default: return try value.same(.undefined) ? DateHost.now : numberValue(value)
        }
    }
}
