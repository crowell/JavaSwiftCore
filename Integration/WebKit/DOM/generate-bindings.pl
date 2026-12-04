# Parse the pinned WebCore IDL with WebKit's own parser. Opt into reviewed
# native calls; an unfamiliar exposure condition or parameter must fail the build.
use strict;
use warnings;
use IDLParser;
use JSON::PP;
use CodeGenerator;
use CodeGeneratorJS;
use File::Spec;

my ($core, $output) = @ARGV;
sub contents {
    my ($path) = @_;
    open my $file, '<', $path or die "$path: $!";
    local $/;
    return <$file>;
}
sub write_output {
    my ($name, $source) = @_;
    my $path = "$output/$name";
    return if -e $path && contents($path) eq $source;
    open my $file, '>', $path or die "$path: $!";
    print {$file} $source;
    close $file or die "$path: $!";
}

my %selected = (
    'Node' => [qw(nodeType nodeName baseURI getRootNode isConnected hasChildNodes childNodes parentElement ownerDocument parentNode firstChild lastChild previousSibling nextSibling nodeValue textContent contains isEqualNode isSameNode compareDocumentPosition appendChild insertBefore replaceChild removeChild)],
    'CharacterData' => [qw(length data appendData)],
    'DocumentType' => [qw(name publicId systemId)],
    'ParentNode' => [qw(childElementCount firstElementChild lastElementChild querySelector querySelectorAll)],
    'NonDocumentTypeChildNode' => [qw(previousElementSibling nextElementSibling)],
    'Element' => [qw(prefix namespaceURI localName tagName hasAttributes getAttribute hasAttribute closest matches)],
    'Element+CSSOMView' => [qw(clientTop clientLeft clientWidth clientHeight scrollWidth scrollHeight)],
    'Document' => [qw(URL documentURI compatMode characterSet charset inputEncoding contentType documentElement doctype createElement createTextNode createComment createCDATASection createDocumentFragment)],
    'NonElementParentNode' => [qw(getElementById)],
);
my %receiver = (
    Node => ['node', 'Node'], ParentNode => ['parentNode', 'ContainerNode'],
    NonDocumentTypeChildNode => ['nonDocumentTypeChildNode', 'Node'], Element => ['element', 'Element'],
    CharacterData => ['characterData', 'CharacterData'], DocumentType => ['documentType', 'DocumentType'],
    'Element+CSSOMView' => ['element', 'Element'], Document => ['document', 'Document'],
    NonElementParentNode => ['document', 'Document'],
);
my $attributes = decode_json(contents("$core/bindings/scripts/IDLAttributes.json"))->{attributes};
my (@members, @calls, @swift);
my @nodeConstants;
for my $file (sort keys %selected) {
    my ($surface, $class) = @{$receiver{$file}};
    my $document = IDLParser->new(1)->Parse(File::Spec->rel2abs("$core/dom/$file.idl"), '', $attributes);
    my ($interface) = @{$document->interfaces};
    if ($file eq 'Node') {
        for my $constant (@{$interface->constants}) {
            my ($name, $value) = ($constant->name, $constant->value);
            die "Review Node.$name" unless $constant->type->name eq 'unsigned short' && $value =~ /^(?:[0-9]+|0x[[:xdigit:]]+)$/;
            push @nodeConstants, qq{    ("$name", $value),};
        }
    }
    for my $name (@{$selected{$file}}) {
        my @matches = grep { $_->name eq $name } (@{$interface->attributes}, @{$interface->operations});
        die "Expected one $file.$name" unless @matches == 1;
        my $member = $matches[0];
        my $getter = ref($member) eq 'IDLAttribute';
        my $nodeText = $file eq 'Node' && ($name eq 'nodeValue' || $name eq 'textContent');
        my $childMutation = $file eq 'Node' && $name =~ /^(appendChild|insertBefore|replaceChild|removeChild)$/;
        my $characterData = $file eq 'CharacterData' && $name eq 'data';
        die "Unsupported mutable/static $name" if $member->isStatic || ($getter && !$member->isReadOnly && !$nodeText && !$characterData);
        die "Review nullable DOMString on $name" if $nodeText && (!$member->type->isNullable || $member->type->name ne 'DOMString');
        die "Review LegacyNullToEmptyString on $name" if $characterData && !exists $member->type->extendedAttributes->{LegacyNullToEmptyString};
        for my $attribute (keys %{$member->extendedAttributes}) {
            next if $attribute =~ /^(DOMJIT|ImplementedAs)$/;
            next if $attribute eq 'NewObject' && $file eq 'ParentNode' && $name eq 'querySelectorAll';
            next if $attribute eq 'SameObject' && $file eq 'Node' && $name eq 'childNodes';
            next if $attribute eq 'CustomGetter' && $file eq 'Node' && $name eq 'nodeType';
            next if $attribute eq 'NewObject' && $file eq 'Document' && $name =~ /^create(Element|TextNode|Comment|CDATASection|DocumentFragment)$/;
            next if $attribute eq 'CEReactions' && ($nodeText || $childMutation) && $member->extendedAttributes->{$attribute} eq 'Needed';
            die "Review $attribute on $file.$name";
        }
        my $native = $member->extendedAttributes->{ImplementedAs} // $name;
        my @arguments = $getter ? () : @{$member->arguments};
        my $key = "${class}_$name";
        push @members, $key;
        if ($file eq 'Node' && $name eq 'getRootNode') {
            my ($options) = grep { $_->type->name eq 'GetRootNodeOptions' } @{$document->dictionaries};
            my ($composed) = $options ? @{$options->members} : ();
            die 'Review getRootNode options' unless @arguments == 1 && $arguments[0]->isOptional
                && $arguments[0]->type->name eq 'GetRootNodeOptions' && $member->type->name eq 'Node'
                && $composed && @{$options->members} == 1 && $composed->name eq 'composed'
                && $composed->type->name eq 'boolean' && $composed->default eq 'false';
            push @swift, qq{    bind("$name", .node, .rootNode, .$key)};
            push @calls, "case Member::$key: return nodeResult(*document, &node->getRootNode({ args.booleanValue }));";
            next;
        }
        if ($name eq 'createElement' && $file eq 'Document') {
            die 'Review createElement options' unless @arguments == 2 && $member->type->name eq 'Element'
                && $arguments[0]->type->name eq 'DOMString' && $arguments[1]->isOptional && $arguments[1]->type->isUnion
                && join(',', map { $_->name } @{$arguments[1]->type->subtypes}) eq 'DOMString,ElementCreationOptions';
            push @swift, qq{    bind("$name", .document, .createElement, .$key)};
            push @calls, "case Member::$key: {\n    if (node != document)\n        return { };\n    ElementCreationOptions options;\n    if (args.usesNullRegistry)\n        options.customElementRegistry = nullptr;\n    return exceptionOrResult(*document, document->$native(AtomString { argumentString() }, WTF::move(options)));\n}";
            next;
        }
        if ($file eq 'Node' && @arguments && $arguments[0]->type->name eq 'Node') {
            die "Review node arguments for $name" unless @arguments <= 2;
            my (@setup, @nativeArgs, @returned);
            for my $index (0..$#arguments) {
                my $arg = $arguments[$index];
                die "Review $name argument" if $arg->type->name ne 'Node' || $arg->isOptional || $arg->isVariadic;
                my $id = $index ? 'secondNode' : 'firstNode';
                my $nullable = $arg->type->isNullable;
                my $guard = $nullable ? "args.$id && !$id" : "!$id";
                push @setup, "    RefPtr $id = scopedNode(*document, args.$id);\n    if ($guard)\n        return { };";
                push @nativeArgs, $nullable ? ($childMutation ? "WTF::move($id)" : "$id.get()") : "*$id";
                push @returned, $index if exists $arg->extendedAttributes->{ReturnValue} || exists $arg->type->extendedAttributes->{ReturnValue};
            }
            my $kind = @arguments == 1 ? ($arguments[0]->type->isNullable ? 'nullableNodeMethod' : 'nodeMethod')
                : ($arguments[1]->type->isNullable ? 'nodeAndNullableNodeMethod' : 'twoNodeMethod');
            my $call = "node->$native(" . join(', ', @nativeArgs) . ")";
            if ($childMutation) {
                die "Review node result for $name" unless @returned == 1 && $member->type->name eq 'Node';
                push @setup, "    CustomElementReactionStack reactions { nullptr };", "    auto result = $call;",
                    "    if (result.hasException())\n        return exceptionOrResult(*document, WTF::move(result));",
                    "    return { Result::Kind::argument, $returned[0] };";
            } else {
                die "Review result of $name" unless $member->type->name =~ /^(boolean|unsigned short)$/;
                push @setup, "    return wrap($call);";
            }
            push @calls, join("\n", "case Member::$key: {", @setup, "}");
            push @swift, qq{    bind("$name", .node, .$kind, .$key)};
            next;
        }
        my @args;
        for my $arg (@arguments) {
            die "Review argument to $file.$name" if @args || $arg->type->name ne 'DOMString'
                || $arg->type->isNullable || $arg->isVariadic || $arg->isOptional;
            die "Review argument attributes for $name" if grep { $_ ne 'AtomString' && !($_ eq 'RequiresExistingAtomString' && $name eq 'getElementById') }
                (keys %{$arg->extendedAttributes}, keys %{$arg->type->extendedAttributes});
            my %attributes = (%{$arg->extendedAttributes}, %{$arg->type->extendedAttributes});
            push @args, exists $attributes{RequiresExistingAtomString} ? 'argumentString().toExistingAtomString()'
                : exists $attributes{AtomString} ? 'AtomString { argumentString() }' : 'argumentString()';
        }
        my $call = "object->$native(" . join(', ', @args) . ")";
        my $type = $member->type->name;
        my $result = "wrap($call)";
        if ($name eq 'childNodes' || $name eq 'querySelectorAll') {
            die "Review $file.$name" unless $type eq 'NodeList' && !$member->type->isNullable;
            if ($name eq 'childNodes') {
                die 'Expected a same-object child node list' unless $getter && exists $member->extendedAttributes->{SameObject};
                $result = "nodeListResult(*document, $call, node.get())";
            } else {
                die 'Expected a new selector result' unless !$getter && exists $member->extendedAttributes->{NewObject};
                $result = "exceptionOrResult(*document, $call)";
            }
        } elsif ($name eq 'querySelector' || $name eq 'closest' || $name eq 'matches') {
            die "Review selector return type $type" unless $type eq ($name eq 'matches' ? 'boolean' : 'Element');
            $result = "exceptionOrResult(*document, $call)";
        } elsif ($name eq 'createCDATASection' && $type eq 'CDATASection') {
            $result = "exceptionOrResult(*document, $call)";
        } elsif ($type eq 'Element' || $type eq 'Node' || $type eq 'DocumentType') {
            $call .= '.get()' if $name eq 'getElementById';
            $result = "nodeResult(*document, $call)";
        } elsif ($type =~ /^(Text|Comment|DocumentFragment)$/) {
            $result = "nodeResult(*document, $call.ptr())";
        } elsif ($type eq 'Document' && $name eq 'ownerDocument') {
            $result = 'object->isDocumentNode() ? Result { Result::Kind::nullValue } : Result { Result::Kind::document }';
        } elsif ($type eq 'undefined' && $file eq 'CharacterData' && $name eq 'appendData') {
            $result = "$call;\n    return { Result::Kind::undefined }";
        } else {
            die "Review return type $type" unless $type =~ /^(DOMString|USVString|boolean|long|unsigned long|unsigned short)$/;
        }
        my $object = $class eq 'Node' ? 'node' : "dynamicDowncast<$class>(node)";
        my $receiverCheck = "    RefPtr object = $object;\n    if (!object)\n        return { };";
        my $invoke = $type eq 'undefined' ? $result : "return $result";
        push @calls, "case Member::$key: {\n$receiverCheck\n    $invoke;\n}";
        my $kind = $getter ? 'getter' : @args ? 'stringMethod' : 'method';
        $kind = 'childNodesGetter' if $file eq 'Node' && $name eq 'childNodes';
        push @swift, qq{    bind("$name", .$surface, .$kind, .$key)};
        if ($file eq 'NonElementParentNode') {
            my $fragmentKey = "DocumentFragment_$name";
            push @members, $fragmentKey;
            push @calls, "case Member::$fragmentKey: {\n    RefPtr object = dynamicDowncast<DocumentFragment>(node);\n    if (!object)\n        return { };\n    return $result;\n}";
            push @swift, qq{    bind("$name", .documentFragment, .$kind, .$fragmentKey)};
        }
        if ($nodeText || $characterData) {
            my $setter = "${class}_set" . ucfirst($name);
            push @members, $setter;
            my $call = "object->set" . ucfirst($name) . "(argumentString())";
            my $body = $nodeText ? "CustomElementReactionStack reactions { nullptr };\n    return exceptionOrResult(*document, $call);"
                : "$call;\n    return { Result::Kind::undefined };";
            push @calls, "case Member::$setter: {\n$receiverCheck\n    $body\n}";
            my $setterKind = $nodeText ? 'nullableTextSetter' : 'characterDataSetter';
            push @swift, qq{    bind("$name", .$surface, .$setterKind, .$setter)};
        }
    }
}
# HTMLScriptElement overrides Node.textContent with a Trusted Types sink.
my $scriptIDL = IDLParser->new(1)->Parse(File::Spec->rel2abs("$core/html/HTMLScriptElement.idl"), '', $attributes);
my ($scriptInterface) = @{$scriptIDL->interfaces};
my ($scriptText) = grep { $_->name eq 'textContent' } @{$scriptInterface->attributes};
die 'Review HTMLScriptElement.textContent' unless $scriptText && !$scriptText->isReadOnly && $scriptText->type->isNullable
    && $scriptText->type->isUnion && join(',', map { $_->name } @{$scriptText->type->subtypes}) eq 'TrustedScript,DOMString';
for my $setter (0, 1) {
    my $key = $setter ? 'HTMLScriptElement_setTextContent' : 'HTMLScriptElement_textContent';
    my $kind = $setter ? 'nullableTextSetter' : 'getter';
    push @members, $key;
    my $result = $setter ? 'exceptionOrResult(*document, object->setTextContent(Variant<Ref<TrustedScript>, String> { argumentString() }))'
        : 'wrap(object->textContent())';
    push @calls, "case Member::$key: {\n    RefPtr object = dynamicDowncast<HTMLScriptElement>(node);\n    if (!object)\n        return { };\n    return $result;\n}";
    push @swift, qq{    bind("textContent", .scriptElement, .$kind, .$key)};
}
my $generator = CodeGenerator->new('SwiftDOM', $output, $output, 0, 0, undef, $attributes, {});

# Use the same native getter, setter and content attribute that WebKit's JS
# generator selects. Only unconditional, non-nullable HTML reflections with
# supported Web IDL conversions participate.
my %htmlInterfaces = (HTMLElement => 1, HTMLScriptElement => 1);
for my $path (sort glob "$core/html/HTML*Element.idl") {
    my $doc = IDLParser->new(1)->Parse(File::Spec->rel2abs($path), '', $attributes);
    my ($interface) = @{$doc->interfaces};
    next unless $interface && $interface->parentType;
    my $class = $interface->type->name;
    next unless $class eq 'HTMLElement' || $interface->parentType->name eq 'HTMLElement';
    my $exposure = $interface->extendedAttributes;
    next unless ($exposure->{Exposed} // '') eq 'Window';
    next if grep { /^(Conditional|Enabled|SecureContext|PrivateIdentifier)/ } keys %$exposure;
    for my $member (@{$interface->attributes}) {
        my $attributes = $member->extendedAttributes;
        next unless exists $attributes->{Reflect} || exists $attributes->{ReflectURL};
        next if $member->isReadOnly || $member->isStatic || $member->type->isNullable;
        next if grep { !/^(Reflect|ReflectURL|CEReactions)$/ } keys %$attributes;
        next if grep { !/^(AtomString|LegacyNullToEmptyString)$/ } keys %{$member->type->extendedAttributes};
        my $type = $member->type->name;
        next unless $type =~ /^(DOMString|USVString|boolean|long|unsigned long)$/;
        my $reactions = $attributes->{CEReactions} // 'NotNeeded';
        die "Review reactions on $class" unless $reactions =~ /^(Needed|NotNeeded)$/;
        my %includes;
        my ($getter, $getAttr) = $generator->GetterExpression(\%includes, $class, $member);
        my ($setter, $setAttr) = $generator->SetterExpression(\%includes, $class, $member);
        my $name = $member->name;
        $htmlInterfaces{$class} = 1;
        my $guard = "    RefPtr element = dynamicDowncast<HTMLElement>(node);\n    if (!element";
        $guard .= " || htmlInterface(*element) != HTMLInterface::$class" unless $class eq 'HTMLElement';
        $guard .= ")\n        return { };";
        my $key = "${class}_$name";
        my $read = "element->$getter(" . ($getAttr // '') . ")";
        $read .= '.string()' if $getter eq 'getURLAttributeForBindings';
        my $result = $type =~ /String$/ ? "reflectedStringResult($read)" : "wrap($read)";
        my $kind = $type eq 'long' ? 'longSetter' : $type eq 'unsigned long' ? 'unsignedLongSetter'
            : $type eq 'boolean' ? 'booleanSetter' : $type eq 'USVString' ? 'scalarStringSetter'
            : exists $member->type->extendedAttributes->{LegacyNullToEmptyString} ? 'characterDataSetter' : 'stringSetter';
        my $argument = $type eq 'long' ? 'static_cast<int32_t>(args.integerValue)'
            : $type eq 'unsigned long' ? 'static_cast<uint32_t>(args.integerValue)'
            : $type eq 'boolean' ? 'args.booleanValue' : 'AtomString { argumentString() }';
        my $setKey = "${class}_set" . ucfirst($name);
        my $scope = $reactions eq 'Needed' ? "    CustomElementReactionStack reactions { nullptr };\n" : '';
        push @members, $key, $setKey;
        push @calls, "case Member::$key: {\n$guard\n    return $result;\n}",
            "case Member::$setKey: {\n$guard\n${scope}    element->$setter($setAttr, $argument);\n    return { Result::Kind::undefined };\n}";
        push @swift, qq{    bind("$name", .htmlElement("$class"), .getter, .$key)},
            qq{    bind("$name", .htmlElement("$class"), .$kind, .$setKey)};
    }
}
my @types = sort keys %htmlInterfaces;
write_output('HTMLInterface.h', "enum class HTMLInterface : uint8_t { none, " . join(', ', @types) . " };\n");
my @tags;
for my $line (split /\n/, contents("$core/html/HTMLTagNames.in")) {
    next unless $line =~ /^([a-z][a-z0-9]*)\b(.*)$/;
    my ($tag, $options) = ($1, $2);
    next if $options =~ /^=/ || $options =~ /\bconditional=/;
    my ($class) = $options =~ /\bJSInterfaceName=(\w+)/;
    ($class) = $options =~ /\binterfaceName=(\w+)/ unless $class;
    $class //= 'HTML' . ucfirst($tag) . 'Element';
    next unless $class ne 'HTMLElement' && $htmlInterfaces{$class};
    push @tags, "case ElementName::HTML_$tag: return HTMLInterface::$class;";
}
write_output('HTMLInterfaces.inc', join("\n", @tags) . "\n");
my @swiftTypes = ('func htmlInterfaceName(_ type: SwiftDOM.HTMLInterface) -> String? {', '    switch type {');
push @swiftTypes, map { qq{    case .$_: return "$_"} } @types;
push @swiftTypes, '    default: return nil', '    }', '}';
write_output('DOMMembers.h', "enum class Member : int32_t {\n    " . join(",\n    ", @members) . "\n};\n");
write_output('DOMCalls.inc', join("\n", @calls) . "\n");
write_output('GeneratedDOM.swift', "import WebCoreDOM\nimport Interpreter\n\n" . "let webCoreNodeConstants: [(String, UInt16)] = [\n" . join("\n", @nodeConstants) . "\n]\n\n" . join("\n", @swiftTypes) . "\n\nfunc installGeneratedDOM(_ bind: (String, WebDOMInterface, WebDOMMember, SwiftDOM.Member) -> Void) {\n" . join("\n", @swift) . "\n}\n");

# Install the same DOMException legacy constants and name-to-code table as WebCore.
my $exceptions = IDLParser->new(1)->Parse(File::Spec->rel2abs("$core/dom/DOMException.idl"), '', $attributes);
my ($exception) = @{$exceptions->interfaces};
my %constants = map { $_->name => 0 + $_->value } @{$exception->constants};
my %codes = contents("$core/dom/DOMException.cpp") =~ /DOMException::Description \{ "([A-Za-z]+)"_s, "[^"\n]*"_s, ([1-9][0-9]*) \}/g;
die "Unexpected DOMException definitions" unless $constants{SYNTAX_ERR} == 12 && $codes{SyntaxError} == 12
    && scalar(keys %constants) == 25 && scalar(keys %codes) == 22;
my $json = JSON::PP->new->canonical;
write_output('DOMExceptionCodes.js', "const exceptionConstants = " . $json->encode(\%constants)
    . ";\nconst exceptionCodes = " . $json->encode(\%codes) . ";\n");

# Swift interprets browser API enum strings. Verify the numeric result against
# each named C++ enumerator at compile time before passing it to WebCore.
my @enumFiles = (
    (map { "Modules/fetch/$_" } qw(FetchRequestCache FetchRequestCredentials FetchRequestDestination FetchRequestMode FetchRequestRedirect FetchReferrerPolicy IPAddressSpace RequestPriority)),
    (map { "Modules/webaudio/$_" } qw(AudioContextLatencyCategory AutomationRate ChannelCountMode ChannelInterpretation)),
    qw(workers/WorkerType workers/service/RouterSourceEnum workers/service/RunningStatus workers/service/ServiceWorkerUpdateViaCache workers/service/ServiceWorker),
);
CodeGeneratorJS->new($generator, 0);
my @swiftEnums = ("import Foundation", "", "extension WebCoreBindings {");
my @nativeEnums;
for my $file (@enumFiles) {
    my $document = IDLParser->new(1)->Parse(File::Spec->rel2abs("$core/$file.idl"), '', $attributes);
    my ($name) = $file =~ m{([^/]+)$};
    my $state = $name eq 'ServiceWorker';
    $name = 'ServiceWorkerState' if $state;
    my ($enum) = grep { $_->type->name eq $name } @{$document->enumerations};
    die "Missing enum $name" unless $enum;
    my $type = $state ? 'ServiceWorker::State' : $name;
    my $condition = $generator->GenerateConditionalString($enum);
    $condition = 'ENABLE(WEB_AUDIO)' if !$condition && $file =~ m{/webaudio/};
    push @nativeEnums, "#if $condition" if $condition;
    my @values = @{$enum->values};
    my @cases;
    for my $index (0..$#values) {
        my $value = $values[$index];
        die "Review non-ASCII enum literal in $name" unless $value =~ /^[a-z0-9-]*$/;
        my $member = CodeGeneratorJS::GetEnumerationValueName($value);
        push @nativeEnums, "static_assert(static_cast<NSInteger>(${type}::$member) == $index);";
        push @cases, $state ? qq{        case $index: return "$value"} : qq{        case "$value": return $index};
    }
    if ($state) {
        push @swiftEnums, "    \@objc(serviceWorkerState:) public static func serviceWorkerState(_ index: Int) -> String? {",
            "        switch index {", @cases, "        default: return nil", "        }", "    }";
    } else {
        push @swiftEnums, "    \@objc(parse$name:) public static func parse$name(_ value: String) -> Int {",
            "        switch value {", @cases, "        default: return -1", "        }", "    }";
        push @nativeEnums, "static std::optional<$type> parseSwiftEnum(std::type_identity<$type>, NSString *value)",
            "{", "    auto index = [WebJavaSwiftDOMBindings parse${name}:value];",
            "    if (index < 0)", "        return std::nullopt;", "    return static_cast<$type>(index);", "}";
    }
    push @nativeEnums, "#endif" if $condition;
    push @nativeEnums, "";
}
push @swiftEnums, "}";
write_output('GeneratedEnums.swift', join("\n", @swiftEnums) . "\n");
write_output('SwiftEnumConversions.inc', join("\n", @nativeEnums));
