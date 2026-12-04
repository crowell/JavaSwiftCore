#!/usr/bin/env python3
"""Generate Intl locale data from a Unicode CLDR core archive and IANA zone.tab."""
import argparse
from collections import defaultdict
from pathlib import Path
import re
import xml.etree.ElementTree as ET
import zipfile


def icu_region_zones(directory):
    """Read zoneinfo64 and timezoneTypes exported using ICU's derb."""
    zone_info = (directory / "zoneinfo64.txt").read_text()
    zone_types = (directory / "timezoneTypes.txt").read_text()

    def section(text, name):
        return text.split("    " + name + "{", 1)[1].split("\n    }", 1)[0]

    def identifiers(table):
        return {key.replace(":", "/") for key in
                re.findall(r"^            (\S+) \{", section(zone_types, table), re.MULTILINE)}

    names = re.findall(r'"([^"]+)"', section(zone_info, "Names"))
    regions = re.findall(r'"([^"]+)"', section(zone_info, "Regions"))
    records = re.findall(r"^        (\{|:int \{ \d+ \})\s*$", section(zone_info, "Zones"), re.MULTILINE)
    if not names or len(names) != len(regions) or len(names) != len(records):
        raise ValueError("ICU time zone names, regions and records must share an index")
    preferred, aliases = identifiers("typeMap"), identifiers("typeAlias")
    zones = defaultdict(set)
    for name, region, record in zip(names, regions, records):
        # ICU first resolves CLDR identifiers and falls back to tzdb links for
        # names without a CLDR mapping. Etc/Unknown is its invalid-zone sentinel.
        if name != "Etc/Unknown" and (name in preferred or record == "{" and name not in aliases):
            zones[region].add(name)
    return zones


def generate(archive, zone_table, icu_zones=None):
    tables = {}
    def xml(name):
        return ET.fromstring(archive.read("common/" + name + ".xml"))
    meta = xml("supplemental/supplementalMetadata")
    for key in ("language", "script", "territory", "variant", "subdivision"):
        tables[key + "Aliases"] = {
            e.get("type").lower().replace("_", "-"): e.get("replacement").replace("_", "-")
            for e in meta.iter(key + "Alias")
        }
    tables["likely"] = {
        e.get("from").replace("_", "-"): e.get("to").replace("_", "-")
        for e in xml("supplemental/likelySubtags").iter("likelySubtag")
    }
    keywords, supported, collation_names = {}, defaultdict(set), {}
    for filename in sorted(archive.namelist()):
        if not (filename.startswith("common/bcp47/") and filename.endswith(".xml")):
            continue
        for key in ET.fromstring(archive.read(filename)).iter("key"):
            k = key.get("name")
            for elem in key.findall("type"):
                v = elem.get("name")
                if v.upper() == v:
                    continue
                preferred = elem.get("preferred", v)
                if not elem.get("deprecated"):
                    supported[k].add(v)
                for alias in [v] + elem.get("alias", "").split():
                    if k == "co":
                        collation_names[alias] = preferred
                    if alias != preferred:
                        keywords[k + ":" + alias.lower()] = preferred
    tables["zoneNames"] = {alias.lower(): alias for e in xml("bcp47/timezone").iter("type")
                           if e.get("name") != "unk" for alias in e.get("alias", "").split()}
    tables["keywordAliases"] = keywords
    tables["keywordValues"] = {k: " ".join(sorted(v)) for k,v in supported.items()}
    tables["digits"] = {e.get("id"): e.get("digits") for e in xml("supplemental/numberingSystems").iter("numberingSystem") if e.get("type") == "numeric"}
    supplemental = xml("supplemental/supplementalData")
    tables["calendars"] = {r: " ".join(keywords.get("ca:"+v,v) for v in e.get("ordering").split()) for e in supplemental.iter("calendarPreference") for r in e.get("territories").split()}
    for name in ("firstDay", "weekendStart", "weekendEnd"):
        tables[name] = {r:e.get("day") for e in supplemental.iter(name) if "alt" not in e.attrib for r in e.get("territories").split()}
    collations, default_collations = {}, {}
    for filename in sorted(archive.namelist()):
        if filename.startswith("common/collation/") and filename.endswith(".xml"):
            root = ET.fromstring(archive.read(filename))
            default = root.findtext("./collations/defaultCollation")
            if default:
                default_collations[Path(filename).stem.replace("_","-")] = collation_names.get(default, default)
            values = {collation_names.get(e.get("type"), e.get("type")) for e in root.iter("collation") if "alt" not in e.attrib}
            values.difference_update(["standard","search","private-unihan","private-pinyin","private-kana"])
            if values:
                collations[Path(filename).stem.replace("_","-")] = " ".join(sorted(v for v in values if not v.startswith("private-")))
    tables["collations"] = collations
    tables["defaultCollations"] = default_collations
    # Locale.getTimeZones enumerates ICU canonical identifiers. CLDR keeps
    # the stable ICU name first when IANA changes a location's primary name.
    zone_ids = {alias: aliases[0] for entry in xml("bcp47/timezone").iter("type")
                if (aliases := entry.get("alias", "").split()) for alias in aliases}
    zones = defaultdict(set)
    for line in zone_table.read_text().splitlines():
        if line and not line.startswith("#"):
            region, _, name, *_ = line.split("\t")
            zones[region].add(zone_ids.get(name, name))
    if icu_zones:
        zones = icu_region_zones(icu_zones)
        # JSC's primary zone enumeration accepts geographic names and UTC/GMT.
        # A standalone ICU canonical name with no eligible primary cannot be
        # recovered by the subsequent backward-link enumeration.
        unavailable = {name for names in zones.values() for name in names
                       if "/" not in name and name not in {"UTC", "GMT"}}
        tables["zoneNames"] = {key: name for key, name in tables["zoneNames"].items()
                               if name not in unavailable}
    tables["regionZones"] = {k: " ".join(sorted(v)) for k,v in zones.items()}
    patterns, relative_patterns, parent_locales = {}, {}, {}
    list_aliases, time_separators = {}, {}
    for entry in supplemental.iter("parentLocale"):
        if "component" not in entry.attrib:
            for child in entry.get("locales", "").split():
                parent_locales[child.replace("_","-")] = entry.get("parent").replace("_","-")
    display_names, unit_patterns, clock_patterns, compact_patterns, number_ranges = {}, {}, {}, {}, {}
    units = set("""acre bit byte celsius centimeter day degree fahrenheit fluid-ounce foot gallon
        gigabit gigabyte gram hectare hour inch kilobit kilobyte kilogram kilometer liter megabit
        megabyte meter microsecond mile mile-scandinavian milliliter millimeter millisecond minute
        month nanosecond ounce percent petabyte pound second stone terabit terabyte week yard year""".split())
    for filename in sorted(archive.namelist()):
        if not filename.startswith("common/main/") or not filename.endswith(".xml"):
            continue
        locale = Path(filename).stem.replace("_","-")
        root = ET.fromstring(archive.read(filename))
        for pattern in root.findall('./numbers/miscPatterns[@numberSystem="latn"]/pattern'):
            kind = pattern.get("type")
            if kind in ("range", "approximately") and pattern.text and pattern.text != "↑↑↑" and not pattern.get("alt"):
                number_ranges[locale + ":" + kind] = pattern.text
        for length in root.findall('./numbers/decimalFormats[@numberSystem="latn"]/decimalFormatLength'):
            width = length.get("type")
            if width not in ("short", "long"):
                continue
            for elem in length.findall("decimalFormat/pattern"):
                magnitude, count = elem.get("type"), elem.get("count")
                if magnitude and magnitude.isdigit() and count and elem.text and elem.text != "↑↑↑" and not elem.get("alt"):
                    compact_patterns[f"{locale}:{width}:{len(magnitude)-1}:{count}"] = elem.text
        for elem in root.findall('./numbers/currencyFormats[@numberSystem="latn"]/unitPattern'):
            if elem.get("count") and elem.text and elem.text != "↑↑↑" and not elem.get("alt"):
                unit_patterns[f"{locale}:currency:{elem.get('count')}"] = elem.text
        for length in root.findall("./units/unitLength"):
            width = length.get("type")
            for unit in length.findall("unit"):
                name = unit.get("type").split("-", 1)[-1]
                if not all(part in units for part in name.split("-per-")):
                    continue
                for elem in unit.findall("unitPattern") + unit.findall("perUnitPattern"):
                    if elem.text and elem.text != "↑↑↑" and not any(k in elem.attrib for k in ("alt", "case", "gender")):
                        category = elem.get("count", "per")
                        unit_patterns[":".join([locale, width, name, category])] = elem.text
            compound = length.find("compoundUnit[@type='per']/compoundUnitPattern")
            if compound is not None and compound.text and compound.text != "↑↑↑":
                unit_patterns[locale + ":" + width + ":per"] = compound.text
        for symbols in root.findall("./numbers/symbols"):
            separator = symbols.findtext("timeSeparator")
            if separator and separator != "↑↑↑":
                time_separators[locale + ":" + symbols.get("numberSystem", "latn")] = separator
        clock = root.findtext("./units/durationUnit[@type='hms']/durationUnitPattern")
        if clock and clock != "↑↑↑":
            clock_patterns[locale] = clock
        def display(key, value):
            if value and value != "↑↑↑":
                display_names[locale + ":" + key] = value

        for key, path in [("language", "languages/language"), ("script", "scripts/script"),
                          ("region", "territories/territory"), ("variant", "variants/variant")]:
            for elem in root.findall("./localeDisplayNames/" + path):
                code, alt = elem.get("type").replace("_", "-"), elem.get("alt")
                if alt == "short":
                    display(key + ":" + code + ":short", elem.text)
                elif not alt and (key == "variant" or key == "language" and "-" in code):
                    display(key + ":" + code, elem.text)
        for elem in root.findall("./localeDisplayNames/localeDisplayPattern/*"):
            display(elem.tag, elem.text)
        for elem in root.findall('./localeDisplayNames/types/type[@key="calendar"]'):
            if not elem.get("scope") and not elem.get("alt"):
                code = elem.get("type")
                display("calendar:" + keywords.get("ca:" + code, code), elem.text)
        for currency in root.findall("./numbers/currencies/currency"):
            for symbol in currency.findall("symbol"):
                alt = symbol.get("alt")
                if alt in (None, "narrow", "formal"):
                    display("currency:" + currency.get("type") + ":" + (alt or "short"), symbol.text)
        for field in root.findall("./dates/fields/field"):
            unit = field.get("type")
            if unit.split("-")[0] in {"era", "year", "quarter", "month", "week", "weekday", "day", "dayperiod", "hour", "minute", "second", "zone"}:
                display("field:" + unit, field.findtext("displayName"))
            if unit.split("-")[0] not in {"second","minute","hour","day","week","month","quarter","year"}:
                continue
            keys = [(e.get("type"), e) for e in field.findall("relative")]
            for period in field.findall("relativeTime"):
                keys.extend((period.get("type")+":"+e.get("count"), e) for e in period.findall("relativeTimePattern"))
            for key, elem in keys:
                if elem.text and elem.text != "↑↑↑" and not elem.get("alt"):
                    relative_patterns[locale+":"+unit+":"+key] = elem.text
        for pattern in root.iter("listPattern"):
            kind = pattern.get("type", "standard")
            if locale == "root":
                alias = pattern.find("alias")
                if alias is not None:
                    target = alias.get("path")
                    list_aliases[kind] = target.split("'")[1] if "'" in target else "standard"
            for elem in pattern.findall("listPatternPart"):
                if elem.get("alt") or not elem.text or elem.text == "↑↑↑":
                    continue
                patterns[locale + ":" + kind + ":" + elem.get("type")] = elem.text
    tables["displayNames"] = display_names
    tables["unitPatterns"] = unit_patterns
    tables["clockPatterns"] = clock_patterns
    tables["compactPatterns"] = compact_patterns
    tables["numberRangePatterns"] = number_ranges
    tables["listPatterns"] = patterns
    tables["listAliases"] = list_aliases
    tables["timeSeparators"] = time_separators
    tables["parents"] = parent_locales
    tables["relativePatterns"] = relative_patterns
    for key, filename in (("cardinalRules", "plurals"), ("ordinalRules", "ordinals")):
        rules = {}
        for group in xml("supplemental/" + filename).iter("pluralRules"):
            expr = ";".join(e.get("count") + ":" + (e.text or "").split("@")[0].strip() for e in group.findall("pluralRule"))
            for lang in group.get("locales").split():
                rules[lang.replace("_","-")] = expr
        tables[key] = rules
    ranges = {}
    for group in xml("supplemental/pluralRanges").iter("pluralRanges"):
        for lang in group.get("locales").split():
            for rule in group:
                ranges[lang + ":" + rule.get("start") + ":" + rule.get("end")] = rule.get("result")
    tables["pluralRanges"] = ranges
    license = archive.read("LICENSE").decode().strip()
    lines = ["// Generated from Unicode CLDR 48 and IANA tzdb 2025b by Tools/generate_locale_data.py.", "/*", license, "*/", "enum LocaleData {",
             '    private static func table(_ rows: String) -> [String: String] {',
             '        Dictionary(uniqueKeysWithValues: rows.split(separator: "\\n").map { row in',
             '            let parts = row.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)',
             '            return (String(parts[0]), String(parts[1]))', '        })', '    }']
    for name, rows in tables.items():
        lines.append(f'    static let {name} = table("""')
        for key, value in sorted(rows.items()):
            assert "|" not in key and "\n" not in key + value
            row = (key + "|" + value).replace("\\", "\\\\").replace('"', '\\"')
            lines.append("    " + row)
        lines.append('    """)')
    return "\n".join(lines + ["}", ""])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for param in ("core_zip", "zone_tab", "output"):
        parser.add_argument(param, type=Path)
    parser.add_argument("--icu-zones", type=Path, help="directory containing derb dumps of zoneinfo64 and timezoneTypes")
    args = parser.parse_args()
    with zipfile.ZipFile(args.core_zip) as archive:
        args.output.write_text(generate(archive, args.zone_tab, args.icu_zones))
