#import "JavaSwiftCoreWebKit-Swift.h"
#import "RegularExpression.h"
#import "ImportMap.h"
#import <JavaScriptCore/IntlObject.h>
#import <JavaScriptCore/BuiltinNames.h>
#import <JavaScriptCore/JSGlobalObjectFunctions.h>
#import <JavaScriptCore/SourceProvider.h>
#import "ContentSearchUtilities.h"
#import <JavaScriptCore/JSObjectRef.h>
#import <JavaScriptCore/JSStringRef.h>
#import "JSStringRefCF.h"
#import "OpaqueJSPropertyNameArray.h"
#import <mach-o/dyld.h>
#import <wtf/MainThread.h>
#import <wtf/text/StringView.h>
#include <cmath>
#include <filesystem>
#include <string_view>

using namespace JSC::Yarr;

int main(int argc, char** argv)
{
    if (argc != 2)
        return 1;
    WTF::initializeMainThread();
    @autoreleasepool {
        __block NSString *title = @"";
        auto realm = [[WebJavaSwiftCoreDocumentRealm alloc] initWithReadTitle:^NSString * { return title; }
            writeTitle:^(NSString *value) { title = value; }];
        if ([realm evaluateClassicScript:@"const n = 40; Promise.resolve().then(() => document.title = String(n + 2))" sourceURL:@"https://example.test/"]
            || ![title isEqualToString:@"42"])
            return 1;

        URL sourceURL { "https://me:pass@example.test/module#part"_s };
        auto source = JSC::StringSourceProvider::create(u"const α = 42;"_str, JSC::SourceOrigin { sourceURL }, sourceURL.string(), JSC::SourceTaintedOrigin::Untainted);
        auto otherSource = JSC::StringSourceProvider::create("second"_s, { }, { }, JSC::SourceTaintedOrigin::Untainted);
        JSC::SourceProviderBufferGuard sourceGuard(source.ptr());
        auto sourceID = source->asID();
        if (sourceID == otherSource->asID() || sourceID != source->asID()
            || source->sourceURLStripped() != "https://example.test/module"_s
            || source->codeBlockHashConcurrently(6, 7, JSC::CodeSpecializationKind::CodeForCall).hash() != 0x56a3bc6e
            || source->codeBlockHashConcurrently(6, 7, JSC::CodeSpecializationKind::CodeForConstruct).hash() != 0x56a3bc6f)
            return 1;

        const JSChar characters[] = { 'a', 0, 0xd800 };
        JSStringRef string = JSStringCreateWithCharacters(characters, 3);
        JSStringRetain(string);
        JSStringRelease(string);
        if (JSStringGetLength(string) != 3 || JSStringGetCharactersPtr(string)[2] != 0xd800)
            return 1;
        CFStringRef cf = JSStringCopyCFString(kCFAllocatorDefault, string);
        JSStringRef roundTrip = JSStringCreateWithCFString(cf);
        CFRelease(cf);
        bool equal = JSStringIsEqual(string, roundTrip);
        JSStringRelease(roundTrip);
        JSStringRelease(string);
        if (!equal)
            return 1;
        string = JSStringCreateWithUTF8CString("café");
        char buffer[8];
        bool encoded = JSStringGetUTF8CString(string, buffer, sizeof(buffer)) == 6 && !strcmp(buffer, "café");
        JSStringRelease(string);
        if (!encoded)
            return 1;

        if (!JSC::isStructurallyValidLanguageTag("zh-Hans-CN-u-ca-gregory"_s)
            || JSC::isStructurallyValidLanguageTag("und-1996-1996"_s)
            || JSC::isStructurallyValidLanguageTag("en-u-ca-u-nu-arab"_s)
            || JSC::isStructurallyValidLanguageTag(u"en-\u65e5"_str)
            || JSC::canonicalizeUnicodeLocaleID(StringView("DE-de-u-kn-true"_s)) != "de-DE-u-kn"_s)
            return 1;
        auto& iterator = static_cast<SymbolImpl&>(JSC::Symbols::iteratorSymbol);
        auto& privateKey = static_cast<SymbolImpl&>(JSC::Symbols::getPrivateName);
        if (iterator.isPrivate() || !privateKey.isPrivate() || StringView(iterator) != "Symbol.iterator"_s
            || StringView(privateKey) != "get"_s || &iterator == &privateKey)
            return 1;
        using JSC::jsToNumber;
        if (!std::signbit(jsToNumber("-0"_s)) || jsToNumber("  0b101  "_s) != 5
            || jsToNumber(u"\uFEFF0xffffffffffffffff\u2029"_str) != 0x1p64
            || !std::isinf(jsToNumber("+Infinity"_s)) || !std::isnan(jsToNumber("0o8"_s)))
            return 1;
        if ([WebJavaSwiftCoreImmediateValue numberValue:-0.] != 0x8002000000000000ULL
            || [WebJavaSwiftCoreImmediateValue numberValue:-1.] != 0xfffe0000ffffffffULL
            || [WebJavaSwiftCoreImmediateValue numberValue:NAN] != 0x7ffa000000000000ULL
            || [WebJavaSwiftCoreImmediateValue typeOfValue:0] != WebJavaSwiftCoreImmediateTypeNull)
            return 1;

        auto definition = kJSClassDefinitionEmpty;
        definition.className = "Parent";
        JSClassRef parent = JSClassCreate(&definition);
        const JSStaticValue values[] = { { "value", nullptr, nullptr, kJSPropertyAttributeReadOnly }, { } };
        const JSStaticFunction methods[] = { { "call", nullptr, kJSPropertyAttributeDontDelete }, { } };
        definition.className = "Child";
        definition.parentClass = parent;
        definition.staticValues = values;
        definition.staticFunctions = methods;
        JSClassRef child = JSClassCreate(&definition);
        JSClassRelease(parent);
        if (!child || JSClassRetain(child) != child)
            return 1;
        JSClassRelease(child);
        JSClassRelease(child);

        Vector<Ref<OpaqueJSString>> keys;
        auto collectName = scopedLambda<void(OpaqueJSString&)>([&](OpaqueJSString& name) { keys.append(Ref { name }); });
        OpaqueJSPropertyNameAccumulator accumulator { collectName };
        auto enumerate = [](JSContextRef, JSObjectRef, JSPropertyNameAccumulatorRef names) {
            auto first = adoptRef(JSStringCreateWithUTF8CString("first"));
            JSPropertyNameAccumulatorAddName(names, first.get());
            const JSChar units[] = { 0, 0xd800 };
            auto second = adoptRef(JSStringCreateWithCharacters(units, 2));
            JSPropertyNameAccumulatorAddName(names, second.get());
        };
        enumerate(nullptr, nullptr, &accumulator);
        JSPropertyNameArrayRef names = &OpaqueJSPropertyNameArray::create(WTF::move(keys)).leakRef();
        if (JSPropertyNameArrayRetain(names) != names)
            return 1;
        JSPropertyNameArrayRelease(names);
        if (JSPropertyNameArrayGetCount(names) != 2
            || !JSStringIsEqualToUTF8CString(JSPropertyNameArrayGetNameAtIndex(names, 0), "first"))
            return 1;
        JSStringRef key = JSStringRetain(JSPropertyNameArrayGetNameAtIndex(names, 1));
        JSPropertyNameArrayRelease(names);
        if (JSStringGetLength(key) != 2 || JSStringGetCharactersPtr(key)[0] || JSStringGetCharactersPtr(key)[1] != 0xd800)
            return 1;
        JSStringRelease(key);

        struct Reporter final : JSC::ImportMap::Reporter {
            mutable unsigned warnings { 0 };
            mutable unsigned errors { 0 };
            void reportWarning(const String&) const final { ++warnings; }
            void reportError(const String&) const final { ++errors; }
        } reporter;
        URL base { "https://example.test/main.mjs"_s };
        auto map = JSC::ImportMap::create();
        auto first = JSC::ImportMap::parseImportMapString(R"({"imports":{"pkg/":"./original/","\ud800":"./surrogate.js"},"integrity":{"./empty":"","./hash":"\ud800"}})"_s, base, reporter);
        if (!first)
            return 1;
        map->mergeExistingAndNewImportMaps(WTF::move(*first), reporter);
        const char16_t surrogate[] = { 0xd800 };
        if (map->resolve("pkg/a"_s, base).string() != "https://example.test/original/a"_s
            || map->resolve(String(std::span { surrogate }), base).string() != "https://example.test/surrogate.js"_s
            || map->resolve(String::fromUTF8("�"), base).isValid()
            || map->integrityForURL(URL { base, "./empty"_s }).isNull()
            || !map->integrityForURL(URL { base, "./missing"_s }).isNull()
            || map->integrityForURL(URL { base, "./hash"_s }) != String(std::span { surrogate }))
            return 1;
        auto second = JSC::ImportMap::parseImportMapString(R"({"scopes":{"./":{"pkg/a":"./changed","b":"./b"}}})"_s, base, reporter);
        if (!second)
            return 1;
        map->mergeExistingAndNewImportMaps(WTF::move(*second), reporter);
        if (map->resolve("pkg/a"_s, base).string() != "https://example.test/original/a"_s
            || map->resolve("b"_s, base).string() != "https://example.test/b"_s || reporter.warnings != 1
            || JSC::ImportMap::parseImportMapString(R"({"scopes":[]})"_s, base, reporter) || reporter.errors != 1)
            return 1;

        auto flags = parseFlags("im"_s);
        if (!flags || !flags->contains(Flags::IgnoreCase) || !flags->contains(Flags::Multiline) || parseFlags("uv"_s))
            return 1;
        using namespace Inspector::ContentSearchUtilities;
        if (findStylesheetSourceMapURL("a{} /*# sourceMappingURL= a.map */"_s) != "a.map"_s
            || findStylesheetSourceMapURL("/*@ sourceMappingURL=b.map */"_s) != "b.map"_s
            || !findStylesheetSourceMapURL("/* sourceMappingURL=ignore */"_s).isNull())
            return 1;
        auto searcher = createSearcherForString("a.b"_s, SearchType::ContainsString, SearchCaseSensitive::No);
        if (!searcherMatchesText(searcher, "prefix A.B"_s) || searcherMatchesText(searcher, "axb"_s))
            return 1;
        RegularExpression expression("a.*|b"_s, Flags::IgnoreCase);
        if (!expression.isValid() || expression.matchedLength() != -1 || expression.searchRev("Abb"_s) != 0 || expression.matchedLength() != 3)
            return 1;
        auto copy = expression;
        int length = 99;
        if (copy.match("Abb"_s, 1, &length) != 1 || length != 1 || expression.matchedLength() != 1)
            return 1;
        if (copy.match("x"_s, 0, &length) != -1 || length != 1 || expression.matchedLength() != -1)
            return 1;
        RegularExpression groups("^(a)?()(.)$"_s, Flags::UnicodeSets);
        auto captures = groups.matchWithCaptures(u"\U0001F680"_str);
        if (!captures || captures->size() != 4 || (*captures)[0] != u"\U0001F680"_str
            || !(*captures)[1].isNull() || (*captures)[2].isNull() || !(*captures)[2].isEmpty()
            || (*captures)[3] != u"\U0001F680"_str || groups.matchedLength() != 2
            || groups.matchWithCaptures("xx"_s) || groups.matchedLength() != -1)
            return 1;
        RegularExpression whole("a|ab"_s, { }, MatchMode::EntireInput);
        RegularExpression invalid("a)(b"_s, { }, MatchMode::EntireInput);
        if (!whole.isValid() || whole.match("ab"_s) != 0 || whole.matchedLength() != 2 || invalid.isValid())
            return 1;
        String text = "aaa"_s;
        replace(text, RegularExpression("a"_s), "xy"_s);
        if (text != "xyxyxy"_s)
            return 1;
        replace(text, RegularExpression(""_s), "-"_s);
        if (text != "-xyxyxy"_s)
            return 1;
    }
    bool localRuntime = false;
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        std::string_view path = _dyld_get_image_name(index);
        if (path.find("/JavaScriptCore.framework/") != path.npos)
            return 1;
        if (path.ends_with("/libJavaSwiftCore.dylib"))
            localRuntime = std::filesystem::equivalent(path, std::filesystem::path(argv[1]) / "libJavaSwiftCore.dylib");
    }
    if (!localRuntime)
        return 1;
    puts("Executed Swift page JavaScript and WebKit's native import-map and regular-expression APIs without loading JavaScriptCore.");
    return 0;
}
