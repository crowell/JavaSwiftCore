// Included in ScriptControllerMac.mm in namespace WebCore. Each Swift realm owns
// its objects on the corresponding WebCore execution-context thread.
static NSString *swiftJSON(id value)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return data ? adoptNS([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]).autorelease() : nil;
}

static NSString *swiftReply(id value)
{
    return swiftJSON(@{ @"value": value ?: [NSNull null] });
}

static NSString *swiftExceptionName(ExceptionCode code)
{
    switch (code) {
    case ExceptionCode::TypeError: return @"TypeError";
    case ExceptionCode::RangeError:
    case ExceptionCode::StackOverflowError: return @"RangeError";
    case ExceptionCode::JSSyntaxError: return @"SyntaxError";
    default: return String(DOMException::description(code).name).createNSString().autorelease() ?: @"Error";
    }
}

static NSString *swiftExceptionMessage(const Exception& e)
{
    auto message = e.message().isEmpty() ? String(DOMException::description(e.code()).message) : e.message();
    return message.createNSString().autorelease() ?: swiftExceptionName(e.code());
}

static NSString *swiftError(const Exception& e)
{
    return swiftJSON(@{ @"name": swiftExceptionName(e.code()), @"error": swiftExceptionMessage(e) });
}

static NSNumber *swiftNumericValue(id value)
{
    if ([value isKindOfClass:NSNumber.class])
        return value;
    if ([value isKindOfClass:NSString.class])
        return @([value doubleValue]);
    return @0;
}

static NSString *invalidSwiftArguments()
{
    return @"{\"error\":\"Invalid browser API arguments\",\"name\":\"TypeError\"}";
}

#include "SwiftDOM/SwiftEnumConversions.inc"

template<typename T>
static bool swiftEnum(NSDictionary *options, NSString *key, std::optional<T>& out)
{
    id value = options[key];
    if (!value)
        return true;
    if (![value isKindOfClass:NSString.class])
        return false;
    out = parseSwiftEnum(std::type_identity<T> { }, (NSString *)value);
    return out.has_value();
}

// Response clones share the network read, with independent bodyUsed state.
// Keep opaque bytes inside WebCore even when forwarding a clone to respondWith.
class SwiftResponseBody final : public RefCounted<SwiftResponseBody> {
public:
    using Callback = Function<void(const FetchResponse::ResponseData&, const std::optional<Exception>&)>;
    explicit SwiftResponseBody(FetchResponse& source)
        : m_source(source), m_hidden(source.isBodyNullOrOpaque()), m_null(source.isBodyNull()) { }

    bool hidden() const { return m_hidden; }
    bool isNull() const { return m_null; }
    void consume(Callback&& callback)
    {
        if (m_finished) {
            callback(m_data, m_error);
            return;
        }
        m_callbacks.append(WTF::move(callback));
        if (m_callbacks.size() != 1)
            return;
        Ref source = *m_source;
        if (auto error = source->loadingException()) {
            finish(nullptr, WTF::move(error));
            return;
        }
        if (!source->isBodyReceivedByChunk()) {
            finish(source->consumeBody(), std::nullopt);
            return;
        }
        source->consumeBodyReceivedByChunk([self = Ref { *this }, builder = SharedBufferBuilder { }](auto&& chunk) mutable {
            if (chunk.hasException())
                self->finish(nullptr, chunk.releaseException());
            else if (auto* span = chunk.returnValue())
                builder.append(*span);
            else
                self->finish(builder.takeBufferAsContiguous(), std::nullopt);
        });
    }

private:
    void finish(FetchResponse::ResponseData&& data, std::optional<Exception>&& error)
    {
        m_finished = true;
        m_data = WTF::move(data);
        m_error = WTF::move(error);
        m_source = nullptr;
        for (auto& callback : std::exchange(m_callbacks, { }))
            callback(m_data, m_error);
    }

    RefPtr<FetchResponse> m_source;
    bool m_hidden;
    bool m_null;
    bool m_finished { false };
    FetchResponse::ResponseData m_data { nullptr };
    std::optional<Exception> m_error;
    Vector<Callback> m_callbacks;
};

class SwiftHeaderIterator final : public RefCounted<SwiftHeaderIterator> {
public:
    explicit SwiftHeaderIterator(FetchHeaders& headers)
        : iterator(headers) { }
    FetchHeaders::Iterator iterator;
};

class SwiftBrowserBindings;
static JSC::JSValue messageEncoderForExistingJSCGlobal(JSDOMGlobalObject&, const JSC::PrivateName&, SwiftBrowserBindings&);

class SwiftBackgroundListener final : public EventListener {
public:
    explicit SwiftBackgroundListener(Function<void(ScriptExecutionContext&, Event&)>&& callback)
        : EventListener(NativeEventListenerType)
        , m_callback(WTF::move(callback))
    {
    }
    void handleEvent(ScriptExecutionContext& context, Event& event) final { m_callback(context, event); }
private:
    Function<void(ScriptExecutionContext&, Event&)> m_callback;
};

class SwiftBrowserBindings final : public RefCountedAndCanMakeWeakPtr<SwiftBrowserBindings> {
    using Object = Variant<Ref<URLPattern>, Ref<Worker>, Ref<SharedWorker>, Ref<MessagePort>, Ref<Worklet>, Ref<FetchResponse>, Ref<FetchRequest>, Ref<Blob>, Ref<ServiceWorkerContainer>, Ref<ServiceWorkerRegistration>, Ref<ServiceWorker>, Ref<ServiceWorkerClient>, Ref<AbortSignal>, Ref<FetchHeaders>, Ref<SwiftHeaderIterator>
#if ENABLE(WEB_AUDIO)
        , Ref<AudioContext>, Ref<OfflineAudioContext>, Ref<AudioNode>
#endif
    >;
public:
    SwiftBrowserBindings(ScriptExecutionContext& context, WebJavaSwiftCoreDocumentRealm *realm)
        : m_context(context)
        , m_realm(realm)
    {
    }

    template<typename T> int identifier(T& value) { return [keep(value) intValue]; }

    NSString *invoke(ScriptExecutionContext& context, NSString *op, NSString *payload)
    {
        NSArray *args = [NSJSONSerialization JSONObjectWithData:[payload dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (![args isKindOfClass:NSArray.class])
            return invalidSwiftArguments();

        if ([op isEqualToString:@"urlPattern"] || [op isEqualToString:@"urlPatternExec"] || [op isEqualToString:@"urlPatternTest"])
            return urlPatternOperation(op, args);
        if (NSString *reply = workerOperation(context, op, args))
            return reply;
#if ENABLE(WEB_AUDIO)
        if (NSString *reply = audioOperation(context, op, args))
            return reply;
#endif
        if (NSString *reply = paintOperation(context, op, args))
            return reply;
        if (NSString *reply = fetchOperation(context, op, args))
            return reply;
        if (NSString *reply = serviceWorkerOperation(context, op, args))
            return reply;
        if (NSString *reply = messageOperation(context, op, args))
            return reply;
        return objectOperation(op, args);
    }

private:
    static std::optional<URLPattern::URLPatternInput> urlPatternInput(id input)
    {
        if ([input isKindOfClass:NSString.class])
            return URLPattern::URLPatternInput { String((NSString *)input) };
        if (![input isKindOfClass:NSDictionary.class])
            return std::nullopt;
        NSDictionary *dict = input;
        URLPatternInit init;
        for (NSString *key in dict) {
            if (![dict[key] isKindOfClass:NSString.class])
                return std::nullopt;
        }
        init.baseURL = String((NSString *)dict[@"baseURL"]);
        init.hash = String((NSString *)dict[@"hash"]);
        init.hostname = String((NSString *)dict[@"hostname"]);
        init.password = String((NSString *)dict[@"password"]);
        init.pathname = String((NSString *)dict[@"pathname"]);
        init.port = String((NSString *)dict[@"port"]);
        init.protocol = String((NSString *)dict[@"protocol"]);
        init.search = String((NSString *)dict[@"search"]);
        init.username = String((NSString *)dict[@"username"]);
        return URLPattern::URLPatternInput { WTF::move(init) };
    }

    static NSArray *urlPatternComponent(const URLPatternComponentResult& component)
    {
        NSMutableArray *groups = [NSMutableArray arrayWithCapacity:component.groups.size()];
        for (auto& [name, group] : component.groups) {
            auto* match = std::get_if<String>(&group);
            [groups addObject:@[name.createNSString().get(), match ? (id)match->createNSString().get() : NSNull.null]];
        }
        return @[component.input.createNSString().get(), groups];
    }

    NSString *urlPatternOperation(NSString *op, NSArray *args)
    {
        if (args.count != 3 || (args[2] != NSNull.null && ![args[2] isKindOfClass:NSString.class]))
            return invalidSwiftArguments();
        auto input = urlPatternInput(args[1]);
        if (!input)
            return invalidSwiftArguments();
        String base = args[2] == NSNull.null ? String() : String((NSString *)args[2]);
        if ([op isEqualToString:@"urlPattern"]) {
            if (![args[0] isKindOfClass:NSNumber.class])
                return invalidSwiftArguments();
            auto result = URLPattern::create(WTF::move(*input), WTF::move(base), { .ignoreCase = !![args[0] boolValue] });
            if (result.hasException())
                return swiftError(result.exception());
            Ref pattern = result.releaseReturnValue();
            return swiftReply(@[keep(pattern.get()), pattern->protocol().createNSString().get(),
                pattern->username().createNSString().get(), pattern->password().createNSString().get(),
                pattern->hostname().createNSString().get(), pattern->port().createNSString().get(),
                pattern->pathname().createNSString().get(), pattern->search().createNSString().get(),
                pattern->hash().createNSString().get(), @(pattern->hasRegExpGroups())]);
        }
        auto* pattern = object<URLPattern>(args[0]);
        if (!pattern)
            return invalidSwiftArguments();
        if ([op isEqualToString:@"urlPatternTest"]) {
            auto result = pattern->test(WTF::move(*input), WTF::move(base));
            return result.hasException() ? swiftError(result.exception()) : swiftReply(@(result.returnValue()));
        }
        auto result = pattern->exec(WTF::move(*input), WTF::move(base));
        if (result.hasException())
            return swiftError(result.exception());
        auto match = result.releaseReturnValue();
        if (!match)
            return swiftReply(nil);
        return swiftReply(@[urlPatternComponent(match->protocol), urlPatternComponent(match->username),
            urlPatternComponent(match->password), urlPatternComponent(match->hostname),
            urlPatternComponent(match->port), urlPatternComponent(match->pathname),
            urlPatternComponent(match->search), urlPatternComponent(match->hash)]);
    }

    NSString *workerOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"importScripts"]) {
            auto* scope = dynamicDowncast<WorkerGlobalScope>(context);
            if (!scope)
                return invalidSwiftArguments();
            Vector<Variant<Ref<TrustedScriptURL>, String>> urls;
            for (NSString *url in args) {
                if (![url isKindOfClass:NSString.class])
                    return invalidSwiftArguments();
                urls.append(String(url));
            }
            auto result = scope->importScripts(FixedVector<Variant<Ref<TrustedScriptURL>, String>> { WTF::move(urls) });
            if (result.hasException() && result.exception().code() == ExceptionCode::ExistingExceptionError)
                return @"throw-imported-script";
            return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
        }
        if ([op isEqualToString:@"channel"]) {
            Ref channel = MessageChannel::create(context);
            return swiftReply(@[keep(channel->port1()), keep(channel->port2())]);
        }
        if ([op isEqualToString:@"worker"] || [op isEqualToString:@"shared"]) {
            if (args.count != 2 || ![args[0] isKindOfClass:NSString.class])
                return invalidSwiftArguments();
            WorkerOptions options;
            if ([args[1] isKindOfClass:NSString.class] && [op isEqualToString:@"shared"])
                options.name = String((NSString *)args[1]);
            else {
                if (![args[1] isKindOfClass:NSDictionary.class])
                    return invalidSwiftArguments();
                NSDictionary *dict = args[1];
                std::optional<WorkerType> type;
                std::optional<FetchRequestCredentials> credentials;
                if (!swiftEnum(dict, @"type", type) || !swiftEnum(dict, @"credentials", credentials))
                    return invalidSwiftArguments();
                if (type)
                    options.type = *type;
                if (credentials)
                    options.credentials = *credentials;
                if (dict[@"name"])
                    options.name = String([dict[@"name"] description]);
            }
            if ([op isEqualToString:@"shared"]) {
                auto* document = dynamicDowncast<Document>(context);
                if (!document)
                    return invalidSwiftArguments();
                auto result = SharedWorker::create(*document, String((NSString *)args[0]), Variant<String, WorkerOptions> { WTF::move(options) });
                if (result.hasException())
                    return swiftError(result.exception());
                Ref worker = result.releaseReturnValue();
                return swiftReply(@[keep(worker.get()), keep(worker->port())]);
            }
            auto result = Worker::create(context, JSC::RuntimeFlags::createAllEnabled(), String((NSString *)args[0]), WTF::move(options));
            if (result.hasException())
                return swiftError(result.exception());
            return swiftReply(keep(result.returnValue().get()));
        }
        return nil;
    }

#if ENABLE(WEB_AUDIO)
    NSString *audioOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"processor"]) {
            auto* scope = dynamicDowncast<AudioWorkletGlobalScope>(context);
            if (!scope || args.count != 2 || ![args[0] isKindOfClass:NSString.class] || ![args[1] isKindOfClass:NSArray.class])
                return invalidSwiftArguments();
            Vector<AudioParamDescriptor> descriptors;
            for (NSDictionary *item in args[1]) {
                if (![item isKindOfClass:NSDictionary.class] || !item[@"name"])
                    return invalidSwiftArguments();
                AudioParamDescriptor descriptor;
                descriptor.name = String([item[@"name"] description]);
                if (id n = item[@"defaultValue"])
                    descriptor.defaultValue = [swiftNumericValue(n) floatValue];
                if (id n = item[@"minValue"])
                    descriptor.minValue = [swiftNumericValue(n) floatValue];
                if (id n = item[@"maxValue"])
                    descriptor.maxValue = [swiftNumericValue(n) floatValue];
                std::optional<AutomationRate> rate;
                if (!std::isfinite(descriptor.defaultValue) || !std::isfinite(descriptor.minValue) || !std::isfinite(descriptor.maxValue) || !swiftEnum(item, @"automationRate", rate))
                    return invalidSwiftArguments();
                if (rate)
                    descriptor.automationRate = *rate;
                descriptors.append(WTF::move(descriptor));
            }
            String name((NSString *)args[0]);
            auto factory = [weak = WeakPtr { *this }, name](MessagePort& port, SerializedScriptValue& options) -> AudioWorkletProcessor::SwiftCallbacks {
                auto self = weak.get();
                if (!self)
                    return { };
                NSNumber *instance = self->callRealm(@"newProcessor", @[name.createNSString().get(), self->keep(port), encodeBytes(options.wireBytes().span())]);
                if (![instance isKindOfClass:NSNumber.class])
                    return { };
                auto token = instance.intValue;
                return { [weak, token](const auto& inputs, auto& outputs, const auto& parameters, bool& threw) -> bool {
                    RefPtr self = weak.get();
                    if (!self)
                        return false;
                    NSMutableArray *in = [NSMutableArray array], *out = [NSMutableArray array], *params = [NSMutableArray array];
                    for (auto& bus : inputs) {
                        NSMutableArray *channels = [NSMutableArray array];
                        if (bus) {
                            for (unsigned i = 0; i < bus->numberOfChannels(); ++i)
                                [channels addObject:encodeBytes(asBytes(bus->channel(i)->span()))];
                        }
                        [in addObject:channels];
                    }
                    for (auto& bus : outputs) {
                        NSMutableArray *channels = [NSMutableArray array];
                        for (unsigned i = 0; i < bus->numberOfChannels(); ++i)
                            [channels addObject:@(bus->length())];
                        [out addObject:channels];
                    }
                    for (auto& entry : parameters)
                        [params addObject:@[entry.key.createNSString().get(), encodeBytes(asBytes(entry.value->span()))]];
                    NSArray *result = self->callRealm(@"renderQuantum", @[@(token), in, out, params]);
                    if (![result isKindOfClass:NSArray.class] || result.count != 2 || ![result[1] isKindOfClass:NSArray.class] || [result[1] count] != outputs.size()) {
                        threw = true;
                        return false;
                    }
                    for (size_t b = 0; b < outputs.size(); ++b) {
                        auto& bus = outputs[b];
                        NSArray *channels = result[1][b];
                        if (![channels isKindOfClass:NSArray.class] || channels.count != bus->numberOfChannels()) {
                            threw = true;
                            return false;
                        }
                        for (unsigned i = 0; i < bus->numberOfChannels(); ++i) {
                            auto samples = bus->channel(i)->mutableSpan();
                            if (![channels[i] isKindOfClass:NSString.class]) {
                                threw = true;
                                return false;
                            }
                            auto data = adoptNS([[NSData alloc] initWithBase64EncodedString:channels[i] options:0]);
                            if (!data || [data length] != samples.size_bytes()) {
                                threw = true;
                                return false;
                            }
                            [data getBytes:samples.data() length:samples.size_bytes()];
                        }
                    }
                    return [result[0] boolValue];
                }, [weak, token] {
                    if (RefPtr self = weak.get())
                        self->deliver(@"retire", @[@(token)]);
                } };
            };
            auto result = scope->registerSwiftProcessor(WTF::move(name), WTF::move(descriptors), WTF::move(factory));
            return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
        }
        if ([op isEqualToString:@"audioNode"] && args.count == 4 && [args[1] isKindOfClass:NSString.class] && [args[2] isKindOfClass:NSDictionary.class] && [args[3] isKindOfClass:NSString.class]) {
            BaseAudioContext *audio = object<AudioContext>(args[0]);
            if (!audio)
                audio = object<OfflineAudioContext>(args[0]);
            if (!audio)
                return invalidSwiftArguments();
            NSDictionary *dict = args[2];
            AudioWorkletNodeOptions opts;
            if (id n = dict[@"numberOfInputs"])
                opts.numberOfInputs = [swiftNumericValue(n) unsignedIntValue];
            if (id n = dict[@"numberOfOutputs"])
                opts.numberOfOutputs = [swiftNumericValue(n) unsignedIntValue];
            if (id n = dict[@"channelCount"])
                opts.channelCount = [swiftNumericValue(n) unsignedIntValue];
            if (!swiftEnum(dict, @"channelCountMode", opts.channelCountMode) || !swiftEnum(dict, @"channelInterpretation", opts.channelInterpretation))
                return invalidSwiftArguments();
            if (id counts = dict[@"outputChannelCount"]) {
                if (![counts isKindOfClass:NSArray.class])
                    return invalidSwiftArguments();
                opts.outputChannelCount.emplace();
                for (NSNumber *n in counts)
                    opts.outputChannelCount->append(swiftNumericValue(n).unsignedIntValue);
            }
            if (NSDictionary *params = dict[@"parameterData"]) {
                if (![params isKindOfClass:NSDictionary.class])
                    return invalidSwiftArguments();
                opts.parameterData.emplace();
                for (NSString *key in params)
                    opts.parameterData->append({ String(key), [swiftNumericValue(params[key]) doubleValue] });
            }
            auto data = adoptNS([[NSData alloc] initWithBase64EncodedString:args[3] options:0]);
            if (!data)
                return invalidSwiftArguments();
            auto result = AudioWorkletNode::createWithSerializedOptions(*audio, String((NSString *)args[1]), WTF::move(opts), [&]() -> RefPtr<SerializedScriptValue> {
                return SerializedScriptValue::createFromWireBytes(Vector<uint8_t>(span(data.get())));
            });
            if (result.hasException())
                return swiftError(result.exception());
            auto node = result.releaseReturnValue();
            return swiftReply(@[keep(static_cast<AudioNode&>(node.get())), keep(node->port())]);
        }
        if ([op isEqualToString:@"connect"] && args.count == 4) {
            auto* source = object<AudioNode>(args[0]);
            auto* dest = object<AudioNode>(args[1]);
            if (source && dest) {
                auto result = source->connect(*dest, [swiftNumericValue(args[2]) unsignedIntValue], [swiftNumericValue(args[3]) unsignedIntValue]);
                return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
            }
        }
        if ([op isEqualToString:@"disconnect"] && args.count == 1) {
            if (auto* source = object<AudioNode>(args[0])) {
                source->disconnect();
                return swiftReply(nil);
            }
        }
        if (([op isEqualToString:@"resume"] || [op isEqualToString:@"closeAudio"]) && args.count == 2) {
            auto* audio = object<AudioContext>(args[1]);
            if (!audio)
                return invalidSwiftArguments();
            auto done = [self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](std::optional<Exception>&& error) {
                if (error)
                    self->reject(token.get(), *error);
                else
                    self->deliver(@"resolved", @[token.get(), NSNull.null]);
            };
            if ([op isEqualToString:@"resume"])
                audio->resumeRenderingWithCompletion(WTF::move(done));
            else
                audio->closeWithCompletion(WTF::move(done));
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"render"] && args.count == 2) {
            if (auto* audio = object<OfflineAudioContext>(args[1])) {
                audio->startRendering([self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](ExceptionOr<Ref<AudioBuffer>>&& result) {
                    if (result.hasException()) {
                        self->reject(token.get(), result.exception());
                        return;
                    }
                    auto buffer = result.releaseReturnValue();
                    NSMutableArray *channels = [NSMutableArray array];
                    for (unsigned i = 0; i < buffer->numberOfChannels(); ++i)
                        [channels addObject:encodeBytes(asBytes(buffer->channelData(i)->typedSpan()))];
                    self->deliver(@"resolved", @[token.get(), @[@(buffer->sampleRate()), channels, @YES]]);
                });
                return swiftReply(nil);
            }
        }
        if ([op isEqualToString:@"audio"] || [op isEqualToString:@"offline"]) {
            auto* document = dynamicDowncast<Document>(context);
            if (!document || !document->settings().webAudioEnabled())
                return invalidSwiftArguments();
            auto reply = [&](auto&& result) -> NSString * {
                if (result.hasException())
                    return swiftError(result.exception());
                auto audio = result.releaseReturnValue();
                return swiftReply(@[keep(audio.get()), context.isSecureContext() ? keep(static_cast<Worklet&>(audio->audioWorklet())) : NSNull.null,
                    keep(static_cast<AudioNode&>(audio->destination())), @(audio->sampleRate())]);
            };
            if ([op isEqualToString:@"audio"]) {
                AudioContextOptions options;
                NSDictionary *dict = args.count ? args[0] : @{};
                if (![dict isKindOfClass:NSDictionary.class])
                    return invalidSwiftArguments();
                if (id rate = dict[@"sampleRate"])
                    options.sampleRate = [swiftNumericValue(rate) floatValue];
                if (id hint = dict[@"latencyHint"]) {
                    if ([hint isKindOfClass:NSNumber.class])
                        options.latencyHint = [swiftNumericValue(hint) doubleValue];
                    else {
                        std::optional<AudioContextLatencyCategory> value;
                        if (!swiftEnum(dict, @"latencyHint", value))
                            return invalidSwiftArguments();
                        options.latencyHint = *value;
                    }
                }
                return reply(AudioContext::create(*document, WTF::move(options)));
            }
            if (args.count >= 3)
                return reply(OfflineAudioContext::create(context, [swiftNumericValue(args[0]) unsignedIntValue], [swiftNumericValue(args[1]) unsignedIntValue], [swiftNumericValue(args[2]) floatValue]));
            NSDictionary *dict = args.count ? args[0] : nil;
            if (![dict isKindOfClass:NSDictionary.class] || !dict[@"length"] || !dict[@"sampleRate"])
                return invalidSwiftArguments();
            return reply(OfflineAudioContext::create(context, dict[@"numberOfChannels"] ? [swiftNumericValue(dict[@"numberOfChannels"]) unsignedIntValue] : 1,
                [swiftNumericValue(dict[@"length"]) unsignedIntValue], [swiftNumericValue(dict[@"sampleRate"]) floatValue]));
        }
        return nil;
    }
#endif

    NSString *paintOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"painter"]) {
            auto* scope = dynamicDowncast<PaintWorkletGlobalScope>(context);
            if (!scope || args.count != 4 || ![args[0] isKindOfClass:NSString.class] || ![args[1] isKindOfClass:NSArray.class] || ![args[2] isKindOfClass:NSArray.class])
                return invalidSwiftArguments();
            Vector<AtomString> properties;
            Vector<String> arguments;
            for (id property in args[1])
                properties.append(AtomString { String([property description]) });
            for (id argument in args[2])
                arguments.append(String([argument description]));
            AtomString name { String((NSString *)args[0]) };
            auto result = scope->registerSwiftPaint(name, [weak = WeakPtr { *this }, name](auto& canvas, float width, float height, auto& values, auto& arguments) {
                auto self = weak.get();
                if (!self)
                    return false;
                NSMutableArray *styles = [NSMutableArray array];
                for (auto& [key, value] : values)
                    [styles addObject:@[key.createNSString().get(), value.createNSString().get()]];
                NSMutableArray *args = [NSMutableArray array];
                for (auto& argument : arguments)
                    [args addObject:argument.createNSString().get()];
                id commands = self->callRealm(@"paintOnce", @[name.string().createNSString().get(), @{@"width":@(width), @"height":@(height)}, styles, args]);
                if (![commands isKindOfClass:NSArray.class])
                    return false;
                for (NSArray *command in commands) {
                    if (![command isKindOfClass:NSArray.class] || !command.count)
                        return false;
                    NSString *op = command[0];
                    if ([op isEqual:@"fillStyle"] || [op isEqual:@"strokeStyle"]) {
                        if (command.count != 2)
                            return false;
                        String style([command[1] description]);
                        if ([op isEqual:@"fillStyle"])
                            canvas.setFillStyle(WTF::move(style));
                        else
                            canvas.setStrokeStyle(WTF::move(style));
                        continue;
                    }
                    std::array<double, 4> values { };
                    if (command.count > 5)
                        return false;
                    for (size_t i = 1; i < command.count; ++i) {
                        if (![command[i] respondsToSelector:@selector(doubleValue)])
                            return false;
                        values[i - 1] = [command[i] doubleValue];
                    }
                    if ([op isEqual:@"lineWidth"] && command.count == 2)
                        canvas.setLineWidth(values[0]);
                    else if ([op isEqual:@"fillRect"] && command.count == 5)
                        canvas.fillRect(values[0], values[1], values[2], values[3]);
                    else if ([op isEqual:@"strokeRect"] && command.count == 5)
                        canvas.strokeRect(values[0], values[1], values[2], values[3]);
                    else if ([op isEqual:@"clearRect"] && command.count == 5)
                        canvas.clearRect(values[0], values[1], values[2], values[3]);
                    else if ([op isEqual:@"beginPath"] && command.count == 1)
                        canvas.beginPath();
                    else if ([op isEqual:@"moveTo"] && command.count == 3)
                        canvas.moveTo(values[0], values[1]);
                    else if ([op isEqual:@"lineTo"] && command.count == 3)
                        canvas.lineTo(values[0], values[1]);
                    else if ([op isEqual:@"closePath"] && command.count == 1)
                        canvas.closePath();
                    else if ([op isEqual:@"stroke"] && command.count == 1)
                        canvas.stroke();
                    else if ([op isEqual:@"fill"] && command.count == 1)
                        canvas.fill();
                    else if ([op isEqual:@"save"] && command.count == 1)
                        canvas.save();
                    else if ([op isEqual:@"restore"] && command.count == 1)
                        canvas.restore();
                    else
                        return false;
                }
                return true;
            }, WTF::move(properties), WTF::move(arguments));
            return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
        }
        if ([op isEqualToString:@"paintWorklet"]) {
            auto* document = dynamicDowncast<Document>(context);
            if (!document || !document->settings().cssPaintingAPIEnabled())
                return invalidSwiftArguments();
            return swiftReply(keep(static_cast<Worklet&>(document->ensurePaintWorklet())));
        }
        return nil;
    }

    NSString *fetchOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"headers"] && args.count == 1) {
            std::optional<FetchHeaders::Init> init;
            if (!fillHeaders(args[0], init))
                return invalidSwiftArguments();
            auto result = FetchHeaders::create(WTF::move(init));
            return result.hasException() ? swiftError(result.exception()) : swiftReply(keep(result.returnValue().get()));
        }
        if ([op isEqualToString:@"headerNext"] && args.count == 1) {
            auto* cursor = object<SwiftHeaderIterator>(args[0]);
            if (!cursor)
                return invalidSwiftArguments();
            if (auto field = cursor->iterator.next())
                return swiftReply(@[field->key.createNSString().get(), field->value.createNSString().get()]);
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"header"] && args.count >= 2) {
            auto* headers = object<FetchHeaders>(args[0]);
            if (!headers)
                return invalidSwiftArguments();
            NSString *method = args[1];
            if ([method isEqual:@"iterator"]) {
                auto cursor = adoptRef(*new SwiftHeaderIterator(*headers));
                return swiftReply(keep(cursor.get()));
            }
            if ([method isEqual:@"getSetCookie"]) {
                NSMutableArray *values = [NSMutableArray array];
                for (auto& value : headers->getSetCookie())
                    [values addObject:value.createNSString().get()];
                return swiftReply(values);
            }
            if (args.count < 3 || ![args[2] isKindOfClass:NSString.class])
                return invalidSwiftArguments();
            String name { (NSString *)args[2] };
            if ([method isEqual:@"get"]) {
                auto result = headers->get(name);
                return result.hasException() ? swiftError(result.exception()) : swiftReply(result.returnValue().isNull() ? nil : result.returnValue().createNSString().get());
            }
            if ([method isEqual:@"delete"]) {
                auto result = headers->remove(name);
                return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
            }
            if (args.count != 4 || ![args[3] isKindOfClass:NSString.class])
                return invalidSwiftArguments();
            String value { (NSString *)args[3] };
            auto result = [method isEqual:@"set"] ? headers->set(name, value) : headers->append(name, value);
            return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
        }
        if ([op isEqualToString:@"blob"] && args.count == 2 && [args[0] isKindOfClass:NSArray.class] && [args[1] isKindOfClass:NSDictionary.class]) {
            Vector<BlobPartVariant> parts;
            for (NSDictionary *part in args[0]) {
                auto converted = bodyValue(context, part);
                if (converted.hasException())
                    return swiftError(converted.exception());
                auto value = converted.releaseReturnValue();
                if (auto* string = std::get_if<String>(&value))
                    parts.append(WTF::move(*string));
                else if (auto* blob = std::get_if<Ref<Blob>>(&value))
                    parts.append(WTF::move(*blob));
            }
            NSDictionary *opts = args[1];
            BlobPropertyBag options;
            if (id type = opts[@"type"])
                options.type = String([type description]);
            if (id endings = opts[@"endings"]) {
                if ([endings isEqual:@"native"])
                    options.endings = EndingType::Native;
                else if (![endings isEqual:@"transparent"])
                    return invalidSwiftArguments();
            }
            Ref blob = Blob::create(context, WTF::move(parts), options);
            return swiftReply(@[keep(blob.get()), @(blob->size()), blob->type().createNSString().get() ?: @""]);
        }
        if ([op isEqualToString:@"blobURL"] && args.count == 1) {
            if (auto* blob = object<Blob>(args[0]))
                return swiftReply(DOMURL::createObjectURL(context, *blob).createNSString().get());
        }
        if ([op isEqualToString:@"response"] && args.count == 2 && [args[1] isKindOfClass:NSDictionary.class]) {
            NSDictionary *opts = args[1];
            FetchResponse::Init init;
            if (id status = opts[@"status"])
                init.status = [swiftNumericValue(status) unsignedShortValue];
            if (id statusText = opts[@"statusText"])
                init.statusText = AtomString { String([statusText description]) };
            if (!fillHeaders(opts[@"headers"], init.headers))
                return invalidSwiftArguments();
            std::optional<FetchBody::Init> body;
            if (args[0] != NSNull.null) {
                auto converted = bodyValue(context, args[0]);
                if (converted.hasException())
                    return swiftError(converted.exception());
                body = converted.releaseReturnValue();
            }
            auto result = FetchResponse::create(context, WTF::move(body), WTF::move(init));
            if (result.hasException())
                return swiftError(result.exception());
            return swiftReply(responseInfo(result.returnValue().get()));
        }
        if ([op isEqualToString:@"newAbortSignal"])
            return swiftReply(keep(AbortSignal::create(&context).get()));
        if ([op isEqualToString:@"abort"] && args.count == 1) {
            if (auto* signal = object<AbortSignal>(args[0])) {
                signal->signalAbort(JSC::jsNull());
                return swiftReply(nil);
            }
            return invalidSwiftArguments();
        }
        if ([op isEqualToString:@"fetch"] && args.count == 3 && [args[2] isKindOfClass:NSDictionary.class]) {
            if ([args[1] isKindOfClass:NSString.class])
                return fetch(context, args[0], String((NSString *)args[1]), args[2]);
            if ([args[1] isKindOfClass:NSDictionary.class]) {
                if (auto* request = object<FetchRequest>(args[1][@"request"]))
                    return fetch(context, args[0], Ref { *request }, args[2]);
            }
            return invalidSwiftArguments();
        }
        return nil;
    }

    std::optional<RouterCondition> routerCondition(NSDictionary *dict, unsigned depth)
    {
        if (!depth || ![dict isKindOfClass:NSDictionary.class])
            return std::nullopt;
        RouterCondition condition;
        if (!swiftEnum(dict, @"requestDestination", condition.requestDestination)
            || !swiftEnum(dict, @"requestMode", condition.requestMode)
            || !swiftEnum(dict, @"runningStatus", condition.runningStatus))
            return std::nullopt;
        if (id method = dict[@"requestMethod"]) {
            if (![method isKindOfClass:NSString.class])
                return std::nullopt;
            condition.requestMethod = String((NSString *)method);
        }
        if (id value = dict[@"urlPattern"]) {
            if ([value isKindOfClass:NSNumber.class]) {
                auto* pattern = object<URLPattern>(value);
                if (!pattern)
                    return std::nullopt;
                condition.urlPattern.emplace(Ref { *pattern });
            } else {
                auto input = urlPatternInput(value);
                if (!input)
                    return std::nullopt;
                WTF::switchOn(WTF::move(*input), [&](auto&& input) {
                    condition.urlPattern.emplace(WTF::move(input));
                });
            }
        }
        if (id value = dict[@"not"]) {
            auto inner = routerCondition(value, depth - 1);
            if (!inner)
                return std::nullopt;
            condition.notCondition.emplace(WTF::move(*inner));
        }
        if (id items = dict[@"or"]) {
            if (![items isKindOfClass:NSArray.class])
                return std::nullopt;
            auto& list = condition.orConditions.emplace();
            for (id item in items) {
                auto inner = routerCondition(item, depth - 1);
                if (!inner)
                    return std::nullopt;
                list.append(WTF::move(*inner));
            }
        }
        return condition;
    }

    NSString *addServiceWorkerRoutes(ScriptExecutionContext& context, NSArray *args)
    {
        if (args.count != 3 || ![args[0] isKindOfClass:NSNumber.class] || ![args[1] isKindOfClass:NSNumber.class]
            || ![args[2] isKindOfClass:NSArray.class])
            return invalidSwiftArguments();
        auto* scope = dynamicDowncast<ServiceWorkerGlobalScope>(context);
        auto event = m_events.get([args[1] intValue]);
        if (!scope || !event || !is<InstallEvent>(*event))
            return swiftError(Exception { ExceptionCode::TypeError, "Service worker is not installing"_s });
        Vector<RouterRule> rules;
        for (id item in args[2]) {
            if (![item isKindOfClass:NSDictionary.class])
                return invalidSwiftArguments();
            NSDictionary *rule = item;
            // The service worker server accepts at most ten nested conditions.
            auto condition = routerCondition(rule[@"condition"], 10);
            if (!condition)
                return invalidSwiftArguments();
            id source = rule[@"source"];
            if ([source isKindOfClass:NSString.class]) {
                auto kind = parseSwiftEnum(std::type_identity<RouterSourceEnum> { }, source);
                if (!kind)
                    return invalidSwiftArguments();
                rules.append(RouterRule { WTF::move(*condition), *kind });
            } else if ([source isKindOfClass:NSDictionary.class]) {
                id name = [(NSDictionary *)source objectForKey:@"cacheName"];
                if (name && ![name isKindOfClass:NSString.class])
                    return invalidSwiftArguments();
                rules.append(RouterRule { WTF::move(*condition), RouterSourceDict { String((NSString *)name) } });
            } else
                return invalidSwiftArguments();
        }
        downcast<InstallEvent>(*event).addRoutes(*scope, WTF::move(rules), [self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](ExceptionOr<void>&& result) {
            if (result.hasException())
                self->reject(token.get(), result.exception());
            else
                self->deliver(@"resolved", @[token.get(), NSNull.null]);
        });
        return swiftReply(nil);
    }

    NSString *serviceWorkerOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"addRoutes"])
            return addServiceWorkerRoutes(context, args);
        if ([op isEqualToString:@"serviceContainer"] || [op isEqualToString:@"registerService"] || [op isEqualToString:@"serviceReady"] || [op isEqualToString:@"controller"]) {
            if (!context.isSecureContext() || !context.settingsValues().serviceWorkersEnabled)
                return invalidSwiftArguments();
            if (auto* document = dynamicDowncast<Document>(context); document && document->isSandboxed(SandboxFlag::Origin))
                return swiftError(Exception { ExceptionCode::SecurityError });
            auto* container = context.ensureServiceWorkerContainer();
            if (!container)
                return invalidSwiftArguments();
            if ([op isEqualToString:@"serviceContainer"])
                return swiftReply(keep(*container));
            if ([op isEqualToString:@"controller"])
                return swiftReply(container->controller() ? keep(*container->controller()) : nil);
            if (!args.count || ![args[0] isKindOfClass:NSNumber.class])
                return invalidSwiftArguments();
            auto ready = [self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](Ref<ServiceWorkerRegistration>&& registration) {
                self->deliver(@"resolved", @[token.get(), @[self->keep(registration.get()), registration->scope().createNSString().get()]]);
            };
            if ([op isEqualToString:@"serviceReady"]) {
                container->whenReady(WTF::move(ready));
                return swiftReply(nil);
            }
            if (args.count != 3 || ![args[1] isKindOfClass:NSString.class] || ![args[2] isKindOfClass:NSDictionary.class])
                return invalidSwiftArguments();
            NSDictionary *dict = args[2];
            std::optional<WorkerType> type;
            std::optional<ServiceWorkerUpdateViaCache> cache;
            if (!swiftEnum(dict, @"type", type) || !swiftEnum(dict, @"updateViaCache", cache))
                return invalidSwiftArguments();
            ServiceWorkerRegistrationOptions options { dict[@"scope"] ? String([dict[@"scope"] description]) : String(),
                type.value_or(WorkerType::Classic), cache.value_or(ServiceWorkerUpdateViaCache::Imports) };
            container->addRegistrationWithCallback(String((NSString *)args[1]), options, ServiceWorkerRegistrationCallback {
                [self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }, ready = WTF::move(ready)](ExceptionOr<Ref<ServiceWorkerRegistration>>&& result) mutable {
                    if (result.hasException())
                        self->reject(token.get(), result.exception());
                    else
                        ready(result.releaseReturnValue());
                }
            });
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"registrationWorker"] && args.count == 2) {
            if (auto* registration = object<ServiceWorkerRegistration>(args[0])) {
                ServiceWorker* worker = nullptr;
                if ([args[1] isEqual:@"active"])
                    worker = registration->active();
                else if ([args[1] isEqual:@"waiting"])
                    worker = registration->waiting();
                else if ([args[1] isEqual:@"installing"])
                    worker = registration->installing();
                else
                    return invalidSwiftArguments();
                return swiftReply(worker ? keep(*worker) : nil);
            }
        }
        if ([op isEqualToString:@"serviceState"] && args.count == 1) {
            if (auto* worker = object<ServiceWorker>(args[0]))
                return swiftReply([WebJavaSwiftDOMBindings serviceWorkerState:static_cast<NSInteger>(worker->state())]);
        }
        if ([op isEqualToString:@"unregister"] && args.count == 2) {
            if (auto* registration = object<ServiceWorkerRegistration>(args[1])) {
                registration->unregister([self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](ExceptionOr<bool>&& result) {
                    if (result.hasException())
                        self->reject(token.get(), result.exception());
                    else
                        self->deliver(@"resolved", @[token.get(), @(result.returnValue())]);
                });
                return swiftReply(nil);
            }
        }
        if ([op isEqualToString:@"skipWaiting"] || [op isEqualToString:@"claim"]) {
            auto* scope = dynamicDowncast<ServiceWorkerGlobalScope>(context);
            if (!scope || args.count != 1)
                return invalidSwiftArguments();
            auto token = RetainPtr<NSNumber> { args[0] };
            if ([op isEqualToString:@"skipWaiting"])
                scope->skipWaiting([self = Ref { *this }, token] { self->deliver(@"resolved", @[token.get(), NSNull.null]); });
            else {
                scope->clients().claim(context, [self = Ref { *this }, token](ExceptionOr<void>&& result) {
                    if (result.hasException())
                        self->reject(token.get(), result.exception());
                    else
                        self->deliver(@"resolved", @[token.get(), NSNull.null]);
                });
            }
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"extend"] && args.count == 3 && [swiftNumericValue(args[0]) intValue] < 0) {
            auto event = m_events.get([swiftNumericValue(args[0]) intValue]);
            if (!event)
                return swiftError(Exception { ExceptionCode::InvalidStateError });
            bool respond = [swiftNumericValue(args[2]) boolValue];
            if (respond && event->interfaceType() != EventInterfaceType::FetchEvent)
                return invalidSwiftArguments();
            auto result = respond ? static_cast<FetchEvent&>(*event).beginNativeResponse() : event->beginNativeLifetimePromise();
            if (result.hasException())
                return swiftError(result.exception());
            m_extensions.add([swiftNumericValue(args[1]) intValue], Extension { event, respond });
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"settleExtension"] && args.count == 3) {
            auto found = m_extensions.find([swiftNumericValue(args[0]) intValue]);
            if (found == m_extensions.end())
                return nil;
            auto extension = WTF::move(found->value);
            m_extensions.remove(found);
            bool fulfilled = [swiftNumericValue(args[1]) boolValue];
            if (extension.respond) {
                RefPtr<FetchResponse> response = fulfilled ? object<FetchResponse>(args[2]) : nullptr;
                auto branch = response ? m_responseBranches.find([swiftNumericValue(args[2]) intValue]) : m_responseBranches.end();
                if (branch != m_responseBranches.end() && !branch->value.used) {
                    Ref body = *branch->value.body;
                    branch->value.used = !body->isNull();
                    Ref copy = response->copyResponseMetadata();
                    body->consume([event = Ref { static_cast<FetchEvent&>(*extension.event) }, weak = m_context, copy](const auto& data, const auto& error) {
                        RefPtr context = weak.get();
                        if (!context)
                            return;
                        if (!error)
                            copy->setBodyData(FetchResponse::ResponseData { data }, copy->bodySizeWithPadding());
                        event->finishNativeResponse(error ? nullptr : copy.ptr(), error ? error->message() : String());
                        event->settleNativeLifetimePromise(*context, !error);
                    });
                    return swiftReply(nil);
                }
                if (branch != m_responseBranches.end())
                    response = nullptr;
                static_cast<FetchEvent&>(*extension.event).finishNativeResponse(WTF::move(response), fulfilled ? String() : String([args[2] description]));
            }
            extension.event->settleNativeLifetimePromise(context, fulfilled);
            return swiftReply(nil);
        }
        return nil;
    }

    NSString *messageOperation(ScriptExecutionContext& context, NSString *op, NSArray *args)
    {
        if ([op isEqualToString:@"postWire"] && args.count == 3) {
            auto* target = eventTarget(context, [swiftNumericValue(args[0]) intValue]);
            auto* client = object<ServiceWorkerClient>(args[0]);
            if ((!target && !client) || ![args[1] isKindOfClass:NSString.class] || ![args[2] isKindOfClass:NSArray.class])
                return invalidSwiftArguments();
            auto data = adoptNS([[NSData alloc] initWithBase64EncodedString:args[1] options:0]);
            if (!data)
                return invalidSwiftArguments();
            Vector<Ref<MessagePort>> ports;
            for (NSNumber *id in args[2]) {
                auto* port = dynamicDowncast<MessagePort>(eventTarget(context, swiftNumericValue(id).intValue));
                if (!port)
                    return swiftError(Exception { ExceptionCode::DataCloneError });
                ports.append(*port);
            }
            auto wire = SerializedScriptValue::createFromWireBytes(Vector<uint8_t>(span(data.get())));
            auto send = [&]() -> ExceptionOr<void> {
                if (client)
                    return client->postSerializedMessage(WTF::move(wire), WTF::move(ports), true);
                if (auto* port = dynamicDowncast<MessagePort>(target))
                    return port->postSerializedMessage(WTF::move(wire), WTF::move(ports), true);
                if (auto* worker = dynamicDowncast<ServiceWorker>(target))
                    return worker->postSerializedMessage(WTF::move(wire), WTF::move(ports), true);
                if (auto* worker = dynamicDowncast<Worker>(target))
                    return worker->postSerializedMessage(WTF::move(wire), WTF::move(ports), true);
                if (target == eventTarget(context, 0)) {
                    if (auto* scope = dynamicDowncast<DedicatedWorkerGlobalScope>(context))
                        return scope->postSerializedMessage(WTF::move(wire), WTF::move(ports), true);
                }
                return Exception { ExceptionCode::TypeError };
            };
            auto result = send();
            return result.hasException() ? swiftError(result.exception()) : swiftReply(nil);
        }
        if ([op isEqualToString:@"listen"] && args.count == 6 && [args[1] isKindOfClass:NSString.class]) {
            int identifier = [swiftNumericValue(args[0]) intValue];
            auto* target = eventTarget(context, identifier);
            if (!target)
                return nil;
            int token = [swiftNumericValue(args[2]) intValue];
            AtomString type { String((NSString *)args[1]) };
            AddEventListenerOptions options;
            options.capture = [swiftNumericValue(args[3]) boolValue];
            options.once = [swiftNumericValue(args[4]) boolValue];
            auto listener = adoptRef(*new SwiftBackgroundListener([weak = WeakPtr { *this }, identifier, token](ScriptExecutionContext& context, Event& event) {
                if (RefPtr self = weak.get())
                    self->handleEvent(context, identifier, token, event);
            }));
            target->addEventListener(type, listener.copyRef(), options);
            m_listeners.add(token, Listener { identifier, type, listener.ptr(), options.capture });
            if ([swiftNumericValue(args[5]) boolValue] && type == "message"_s) {
                if (auto* port = dynamicDowncast<MessagePort>(target))
                    port->start();
                if (auto* container = dynamicDowncast<ServiceWorkerContainer>(target))
                    container->startMessages();
            }
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"remove"] && args.count == 1) {
            auto it = m_listeners.find([swiftNumericValue(args[0]) intValue]);
            if (it == m_listeners.end())
                return nil;
            auto r = WTF::move(it->value);
            m_listeners.remove(it);
            if (auto* target = eventTarget(context, r.identifier))
                target->removeEventListener(r.type, *r.listener, { r.capture });
            return swiftReply(nil);
        }
        return nil;
    }

    NSString *objectOperation(NSString *op, NSArray *args)
    {
        unsigned index = [op isEqualToString:@"body"] || [op isEqualToString:@"addModule"] ? 1 : 0;
        if (args.count <= index || ![args[index] isKindOfClass:NSNumber.class])
            return nil;
        int identifier = [args[index] intValue];
        if (identifier >= -1)
            return nil;
        auto found = m_objects.find(identifier);
        if (found == m_objects.end())
            return [op isEqualToString:@"release"] ? swiftReply(nil) : invalidSwiftArguments();
        if ([op isEqualToString:@"release"]) {
            m_responseBranches.remove(identifier);
            m_objects.remove(found);
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"terminate"]) {
            if (auto* worker = std::get_if<Ref<Worker>>(&found->value)) {
                worker->get().terminate();
                return swiftReply(nil);
            }
            return invalidSwiftArguments();
        }
        if ([op isEqualToString:@"portStart"] || [op isEqualToString:@"portClose"]) {
            auto* port = std::get_if<Ref<MessagePort>>(&found->value);
            if (!port)
                return invalidSwiftArguments();
            if ([op isEqualToString:@"portStart"])
                port->get().start();
            else
                port->get().close();
            return swiftReply(nil);
        }
        if ([op isEqualToString:@"addModule"]) {
            auto* worklet = std::get_if<Ref<Worklet>>(&found->value);
            if (!worklet || args.count != 4 || ![args[2] isKindOfClass:NSString.class] || ![args[3] isKindOfClass:NSDictionary.class])
                return invalidSwiftArguments();
            std::optional<FetchRequestCredentials> credentials;
            if (!swiftEnum(args[3], @"credentials", credentials))
                return invalidSwiftArguments();
            WorkletOptions options;
            if (credentials)
                options.credentials = *credentials;
            worklet->get().loadModuleWithCompletion(String((NSString *)args[2]), WTF::move(options), [self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }](std::optional<Exception>&& error) {
                if (error)
                    self->reject(token.get(), *error);
                else
                    self->deliver(@"resolved", @[token.get(), NSNull.null]);
            });
            return swiftReply(nil);
        }
        if (auto* response = std::get_if<Ref<FetchResponse>>(&found->value)) {
            auto branch = m_responseBranches.find(identifier);
            bool used = branch == m_responseBranches.end() ? response->get().isDisturbedOrLocked() : branch->value.used;
            if ([op isEqualToString:@"bodyUsed"])
                return swiftReply(@(used));
            if ([op isEqualToString:@"body"] || [op isEqualToString:@"cloneResponse"]) {
                if (used)
                    return swiftError(Exception { ExceptionCode::TypeError, "Response body has already been consumed"_s });
                Ref source = response->get();
                Ref body = branch == m_responseBranches.end() ? adoptRef(*new SwiftResponseBody(source)) : Ref { *branch->value.body };
                if ([op isEqualToString:@"cloneResponse"]) {
                    m_responseBranches.set(identifier, ResponseBranch { body.ptr(), false });
                    Ref copy = source->copyResponseMetadata();
                    auto metadata = responseInfo(copy);
                    m_responseBranches.set([metadata[0] intValue], ResponseBranch { body.ptr(), false });
                    return swiftReply(metadata);
                }
                if (args.count != 4)
                    return invalidSwiftArguments();
                if (body->hidden())
                    return emptyBody(args[0], args[3]);
                if (branch != m_responseBranches.end())
                    branch->value.used = true;
                body->consume([self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }, kind = RetainPtr<NSString> { args[3] }](const auto& data, const auto& error) {
                    if (error)
                        self->reject(token.get(), *error);
                    else
                        self->resolveBody(token.get(), kind.get(), data);
                });
                return swiftReply(nil);
            }
        }
        if (auto* blob = std::get_if<Ref<Blob>>(&found->value); blob && [op isEqualToString:@"body"] && args.count == 4) {
            blob->get().getSharedBuffer([self = Ref { *this }, token = RetainPtr<NSNumber> { args[0] }, kind = RetainPtr<NSString> { args[3] }](ExceptionOr<Ref<SharedBuffer>> result) {
                if (result.hasException())
                    self->reject(token.get(), result.exception());
                else
                    self->resolveBytes(token.get(), kind.get(), result.returnValue()->span());
            });
            return swiftReply(nil);
        }
        return nil;
    }

    EventTarget* eventTarget(ScriptExecutionContext& context, int identifier)
    {
        if (!identifier) {
            if (auto* scope = dynamicDowncast<DedicatedWorkerGlobalScope>(context))
                return scope;
            if (auto* shared = dynamicDowncast<SharedWorkerGlobalScope>(context))
                return shared;
            return dynamicDowncast<ServiceWorkerGlobalScope>(context);
        }
        auto found = m_objects.find(identifier);
        if (found == m_objects.end())
            return nullptr;
        return WTF::switchOn(found->value, [](auto& obj) -> EventTarget* {
            using T = std::remove_reference_t<decltype(obj.get())>;
            if constexpr (std::same_as<T, MessagePort> || std::same_as<T, Worker> || std::same_as<T, SharedWorker> || std::same_as<T, ServiceWorker> || std::same_as<T, ServiceWorkerRegistration> || std::same_as<T, ServiceWorkerContainer> || std::same_as<T, AbortSignal>)
                return obj.ptr();
            return nullptr;
        });
    }

    void handleEvent(ScriptExecutionContext& context, int identifier, int token, Event& event)
    {
        if (!canEnterBackgroundBinding(context, m_realm.get().get()))
            return;
        NSMutableDictionary *info = [@{ @"type": event.type().string().createNSString().get(), @"target": @(identifier),
            @"ports": @[], @"origin": @"", @"message": @"" } mutableCopy];
        auto retained = adoptNS(info);
        if (event.interfaceType() == EventInterfaceType::InstallEvent && context.settingsValues().serviceWorkerInstallEventEnabled)
            info[@"installEvent"] = @YES;
        if (auto* error = dynamicDowncast<ErrorEvent>(event))
            info[@"message"] = error->message().createNSString().get() ?: @"";
        if (event.interfaceType() == EventInterfaceType::ExtendableEvent || event.interfaceType() == EventInterfaceType::InstallEvent
            || event.interfaceType() == EventInterfaceType::FetchEvent || event.interfaceType() == EventInterfaceType::ExtendableMessageEvent) {
            auto* extendable = static_cast<ExtendableEvent*>(&event);
            m_events.removeIf([](auto& entry) { return !entry.value; });
            int id = nextIdentifier();
            m_events.add(id, *extendable);
            info[@"extension"] = @(id);
        }
        if (event.interfaceType() == EventInterfaceType::FetchEvent) {
            auto& fetch = static_cast<FetchEvent&>(event);
            auto& request = fetch.request();
            info[@"request"] = @[keep(request), request.url().string().createNSString().get(), request.method().createNSString().get(), keep(request.headers())];
        }
        if (event.interfaceType() == EventInterfaceType::ExtendableMessageEvent) {
            auto& message = static_cast<ExtendableMessageEvent&>(event);
            info[@"origin"] = message.origin().createNSString().get() ?: @"";
            NSMutableArray *ports = [NSMutableArray array];
            for (auto& port : message.ports())
                [ports addObject:keep(port.get())];
            info[@"ports"] = ports;
            if (message.source()) {
                WTF::switchOn(*message.source(), [&](auto& source) {
                    using T = std::remove_reference_t<decltype(source.get())>;
                    info[std::same_as<T, MessagePort> ? @"sourcePort" : @"source"] = keep(source.get());
                });
            }
            if (RefPtr wire = message.wireData())
                info[@"wireBytes"] = encodeBytes(wire->wireBytes().span());
            else
                info[@"data"] = encodedEventData(context, message);
        }
        if (event.interfaceType() == EventInterfaceType::MessageEvent) {
            auto* message = static_cast<MessageEvent*>(&event);
            info[@"origin"] = message->origin().createNSString().get() ?: @"";
            NSMutableArray *ports = [NSMutableArray array];
            for (auto& port : message->ports())
                [ports addObject:keep(port.get())];
            info[@"ports"] = ports;
            if (message->source()) {
                if (auto* port = std::get_if<Ref<MessagePort>>(&*message->source()))
                    info[@"sourcePort"] = keep(port->get());
                else if (auto* source = std::get_if<Ref<ServiceWorker>>(&*message->source()))
                    info[@"source"] = keep(source->get());
            }
            if (RefPtr wire = message->wireData()) {
                info[@"wireBytes"] = encodeBytes(wire->wireBytes().span());
            } else if (auto* text = std::get_if<String>(&message->data()))
                info[@"data"] = @[text->createNSString().get() ?: @"", @[]];
            else {
                info[@"data"] = encodedEventData(context, *message);
            }
        }
        deliver(@"event", @[@(token), info]);
    }

    id encodedEventData(ScriptExecutionContext& context, Event& message)
    {
        // A source using WebKit's regular binding already holds a JSC
        // value. Export that value on its original context thread.
        auto realm = m_realm.get();
        if (!realm || !context.vmIfExists())
            return nil;
        auto* global = context.globalObject();
        if (!global)
            return nil;
        JSC::JSLockHolder lock(global->vm());
        if (!m_adapterKey)
            m_adapterKey.emplace(JSC::PrivateName::PrivateSymbol, "JavaSwiftCore background host"_s);
        auto adapter = messageEncoderForExistingJSCGlobal(*downcast<JSDOMGlobalObject>(global), *m_adapterKey, *this);
        if (!adapter || !adapter.isCallable())
            return nil;
        JSC::MarkedArgumentBuffer args;
        args.append(toJS(global, downcast<JSDOMGlobalObject>(global), message));
        NakedPtr<JSC::Exception> exception;
        auto packed = JSC::call(global, adapter, JSC::getCallData(adapter), JSC::jsUndefined(), args, exception);
        if (exception || !packed.isString())
            return nil;
        auto data = asString(packed)->value(global)->createNSString();
        return [NSJSONSerialization JSONObjectWithData:[data dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    }

    static NSString *encodeBytes(std::span<const uint8_t> bytes)
    {
        NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
        return [data base64EncodedStringWithOptions:0];
    }

    int nextIdentifier()
    {
        for (;;) {
            int id = m_next;
            m_next = id == std::numeric_limits<int>::min() ? -2 : id - 1;
            if (!m_objects.contains(id) && !m_events.contains(id))
                return id;
        }
    }

    template<typename T> NSNumber *keep(T& object)
    {
        for (auto& entry : m_objects) {
            if (auto* existing = std::get_if<Ref<T>>(&entry.value); existing && existing->ptr() == &object)
                return @(entry.key);
        }
        int id = nextIdentifier();
        m_objects.add(id, Ref { object });
        return @(id);
    }

    void deliver(NSString *op, NSArray *args)
    {
        RefPtr context = m_context.get();
        auto realm = m_realm.get();
        if (context && realm && canEnterBackgroundBinding(*context, realm.get()))
            (void)[realm dispatchBackground:op payload:swiftJSON(args)];
    }

    id callRealm(NSString *operation, NSArray *arguments)
    {
        auto realm = m_realm.get();
        RefPtr context = m_context.get();
        if (!realm || !context || !canEnterBackgroundBinding(*context, realm.get()))
            return nil;
        NSString *reply = [realm dispatchBackground:operation payload:swiftJSON(arguments)];
        if (!reply)
            return nil;
        NSDictionary *result = [NSJSONSerialization JSONObjectWithData:[reply dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (NSString *error = result[@"error"])
            context->addConsoleMessage(MessageSource::JS, MessageLevel::Error, String(error));
        return result[@"value"];
    }

    void reject(NSNumber *token, const Exception& error)
    {
        deliver(@"rejected", @[token, swiftExceptionName(error.code()), swiftExceptionMessage(error)]);
    }

    template<typename T> T* object(NSNumber *identifier)
    {
        if (![identifier isKindOfClass:NSNumber.class] || identifier.intValue >= -1)
            return nullptr;
        auto it = m_objects.find(identifier.intValue);
        if (it == m_objects.end())
            return nullptr;
        auto* typed = std::get_if<Ref<T>>(&it->value);
        return typed ? typed->ptr() : nullptr;
    }

    ExceptionOr<FetchBody::Init> bodyValue(ScriptExecutionContext& context, NSDictionary *part)
    {
        if ([part isKindOfClass:NSDictionary.class]) {
            if ([part[@"kind"] isEqual:@"text"] && [part[@"text"] isKindOfClass:NSString.class])
                return FetchBody::Init { String((NSString *)part[@"text"]) };
            if ([part[@"kind"] isEqual:@"blob"]) {
                if (auto* blob = object<Blob>(part[@"id"]))
                    return FetchBody::Init { Ref { *blob } };
            }
            if ([part[@"kind"] isEqual:@"bytes"] && [part[@"bytes"] isKindOfClass:NSString.class]) {
                auto data = adoptNS([[NSData alloc] initWithBase64EncodedString:part[@"bytes"] options:0]);
                if (!data)
                    return Exception { ExceptionCode::TypeError };
                return FetchBody::Init { Blob::create(&context, Vector<uint8_t>(span(data.get())), emptyString()) };
            }
        }
        return Exception { ExceptionCode::TypeError };
    }

    static bool fillHeaders(id headers, std::optional<FetchHeaders::Init>& out)
    {
        if (headers) {
            Vector<Vector<String>> rows;
            if ([headers isKindOfClass:NSArray.class]) {
                for (id pair in headers) {
                    if (![pair isKindOfClass:NSArray.class] || [pair count] != 2)
                        return false;
                    rows.append(Vector<String> { String([pair[0] description]), String([pair[1] description]) });
                }
            } else if ([headers isKindOfClass:NSDictionary.class]) {
                for (NSString *key in headers)
                    rows.append(Vector<String> { String(key), String([headers[key] description]) });
            } else
                return false;
            out = WTF::move(rows);
        }
        return true;
    }

    NSArray *responseInfo(FetchResponse& response)
    {
        NSString *type = nil;
        switch (response.type()) {
        case ResourceResponse::Type::Basic: type = @"basic"; break;
        case ResourceResponse::Type::Cors: type = @"cors"; break;
        case ResourceResponse::Type::Default: type = @"default"; break;
        case ResourceResponse::Type::Error: type = @"error"; break;
        case ResourceResponse::Type::Opaque: type = @"opaque"; break;
        case ResourceResponse::Type::Opaqueredirect: type = @"opaqueredirect"; break;
        }
        return @[keep(response), @(response.status()), response.statusText().createNSString().get() ?: @"",
            response.url().createNSString().get() ?: @"", type, @(response.redirected()), keep(response.headers())];
    }

    NSString *fetch(ScriptExecutionContext& context, NSNumber *token, FetchRequest::Info&& resource, NSDictionary *opts)
    {
        auto* signal = object<AbortSignal>(opts[@"signal"]);
        if (opts[@"signal"] && opts[@"signal"] != NSNull.null && !signal)
            return invalidSwiftArguments();
        FetchRequest::Init init;
        init.signal = signal ? JSC::jsNull() : JSC::jsUndefined();
        init.window = opts[@"window"] == NSNull.null ? JSC::jsNull() : JSC::jsUndefined();
        if (opts[@"window"] && opts[@"window"] != NSNull.null)
            return invalidSwiftArguments();
        if (!swiftEnum(opts, @"credentials", init.credentials) || !swiftEnum(opts, @"mode", init.mode)
            || !swiftEnum(opts, @"cache", init.cache) || !swiftEnum(opts, @"redirect", init.redirect)
            || !swiftEnum(opts, @"referrerPolicy", init.referrerPolicy) || !swiftEnum(opts, @"priority", init.priority))
            return invalidSwiftArguments();
        if (!swiftEnum(opts, @"targetAddressSpace", init.targetAddressSpace))
            return invalidSwiftArguments();
        if (opts[@"method"])
            init.method = String([opts[@"method"] description]);
        if (opts[@"referrer"])
            init.referrer = String([opts[@"referrer"] description]);
        if (opts[@"integrity"])
            init.integrity = String([opts[@"integrity"] description]);
        if (opts[@"keepalive"])
            init.keepalive = [swiftNumericValue(opts[@"keepalive"]) boolValue];
        if (!fillHeaders(opts[@"headers"], init.headers))
            return invalidSwiftArguments();
        if (id value = opts[@"body"]; value && value != NSNull.null) {
            auto converted = bodyValue(context, value);
            if (converted.hasException())
                return swiftError(converted.exception());
            init.body.emplace(converted.releaseReturnValue());
        }
        if (auto* document = dynamicDowncast<Document>(context); document && document->quirks().shouldBlockFetchWithNewlineAndLessThan()) {
            if (auto* address = std::get_if<String>(&resource); address && address->contains('\n') && address->contains('<'))
                return swiftError(Exception { ExceptionCode::InvalidStateError });
        }
        auto result = FetchRequest::create(context, WTF::move(resource), WTF::move(init), signal);
        if (result.hasException())
            return swiftError(result.exception());
        Ref request = result.releaseReturnValue();
        if (request->signal().aborted())
            return swiftError(Exception { ExceptionCode::AbortError });
        FetchResponse::fetch(context, request.get(), [self = Ref { *this }, token = RetainPtr { token }, activation = UserGestureIndicator::currentUserGesture()](auto&& result) mutable {
            RefPtr context = self->m_context.get();
            if (!context)
                return;
            context->eventLoop().queueTask(TaskSource::Networking, [self, token, activation = WTF::move(activation), result = WTF::move(result)]() mutable {
                if (result.hasException()) {
                    self->reject(token.get(), result.exception());
                    return;
                }
                Ref response = result.releaseReturnValue();
                auto deliver = [&] {
                    self->deliver(@"resolved", @[token.get(), self->responseInfo(response.get())]);
                };
                if (activation && !activation->hasExpired(UserGestureToken::maximumIntervalForUserGestureForwardingForFetch()) && activation->processingUserGesture()) {
                    UserGestureIndicator gesture(activation, activation->scope(), UserGestureToken::ShouldPropagateToMicroTask::Yes);
                    deliver();
                } else
                    deliver();
            });
        }, cachedResourceRequestInitiatorTypes().fetch);
        return swiftReply(nil);
    }

    NSString *emptyBody(NSNumber *token, NSString *kind)
    {
        resolveBytes(token, kind, { });
        return swiftReply(nil);
    }

    void resolveBytes(NSNumber *token, NSString *kind, std::span<const uint8_t> bytes)
    {
        if ([kind isEqual:@"text"]) {
            auto text = TextResourceDecoder::textFromUTF8(bytes).createNSString();
            deliver(@"resolved", @[token, text.get() ?: @""]);
        } else
            deliver(@"resolved", @[token, encodeBytes(bytes)]);
    }

    void resolveBody(NSNumber *token, NSString *kind, const FetchResponse::ResponseData& data)
    {
        if (auto* buffer = std::get_if<Ref<SharedBuffer>>(&data)) {
            resolveBytes(token, kind, buffer->get().span());
            return;
        }
        auto* form = std::get_if<Ref<FormData>>(&data);
        if (!form) {
            emptyBody(token, kind);
            return;
        }
        if (RefPtr buffer = form->get().asSharedBuffer()) {
            resolveBytes(token, kind, buffer->makeContiguous()->span());
            return;
        }
        RefPtr context = m_context.get();
        if (!context)
            return;
        Ref consumer = FormDataConsumer::create(form->get(), *context, [self = Ref { *this }, token = RetainPtr { token }, kind = RetainPtr { kind }, builder = SharedBufferBuilder { }](auto result) mutable {
            if (result.hasException()) {
                self->reject(token.get(), result.exception());
            } else {
                auto span = result.returnValue();
                if (!span.empty()) {
                    builder.append(span);
                    return true;
                }
                self->resolveBytes(token.get(), kind.get(), builder.takeBufferAsContiguous()->span());
            }
            self->m_formReaders.remove(token.get().intValue);
            return false;
        });
        m_formReaders.add(token.intValue, consumer);
        consumer->start();
    }

    struct ResponseBranch { RefPtr<SwiftResponseBody> body; bool used { false }; };
    HashMap<int, ResponseBranch> m_responseBranches;
    HashMap<int, Ref<FormDataConsumer>> m_formReaders;
    struct Extension { RefPtr<ExtendableEvent> event; bool respond; };
    HashMap<int, WeakPtr<ExtendableEvent>> m_events;
    HashMap<int, Extension> m_extensions;
    struct Listener {
        int identifier;
        AtomString type;
        RefPtr<EventListener> listener;
        bool capture;
    };
    HashMap<int, Listener> m_listeners;
    WeakPtr<ScriptExecutionContext> m_context;
    WeakObjCPtr<WebJavaSwiftCoreDocumentRealm> m_realm;
    std::optional<JSC::PrivateName> m_adapterKey;
    // WTF's default integer hash traits reserve -1 as a deleted key.
    int m_next { -2 };
    HashMap<int, Object> m_objects;
};
