#include <JavaScriptCore/ConsoleMessage.h>
#include <JavaScriptCore/InspectorAgent.h>
#include <JavaScriptCore/InspectorAgentRegistry.h>
#include <JavaScriptCore/InspectorBackendDispatchers.h>
#include <JavaScriptCore/InspectorConsoleAgent.h>
#include <JavaScriptCore/InspectorFrontendChannel.h>
#include <JavaScriptCore/InspectorFrontendDispatchers.h>
#include <JavaScriptCore/InspectorFrontendRouter.h>
#include <JavaScriptCore/InspectorTarget.h>
#include <JavaScriptCore/InspectorTargetAgent.h>
#include <JavaScriptCore/RemoteInspectionTarget.h>
#include <JavaScriptCore/ScriptCallStack.h>
#include <mach-o/dyld.h>
#include <wtf/MainThread.h>
#include <cstdio>
#include <filesystem>
#include <string_view>

using namespace Inspector;

class Channel final : public FrontendChannel {
public:
    ConnectionType connectionType() const final { return ConnectionType::Local; }
    void sendMessageToFrontend(const String& message) final
    {
        auto value = JSON::Value::parseJSON(message);
        last = value ? value->asObject() : nullptr;
        if (last && !last->getString("method"_s).isEmpty())
            lastEvent = last;
    }
    RefPtr<JSON::Object> last;
    RefPtr<JSON::Object> lastEvent;
};

class BrowserAgent final : public BrowserBackendDispatcherHandler {
public:
    CommandResult<void> enable() final { enabled = true; return { }; }
    CommandResult<void> disable() final { enabled = false; return { }; }
    bool enabled { false };
};

class WorkerTarget final : public InspectorTarget {
public:
    String identifier() const final { return "worker-1"_s; }
    InspectorTargetType type() const final { return InspectorTargetType::DedicatedWorker; }
    void connect(FrontendChannel::ConnectionType type) final { connected = type == FrontendChannel::ConnectionType::Local; }
    void disconnect() final { connected = false; }
    void sendMessageToTargetBackend(const String& message) final { received = message; }

    bool connected { false };
    String received;
};

class PageTarget final : public RemoteInspectionTarget {
public:
    Type type() const final { return Type::WebPage; }
    String name() const final { return "Swift page"_s; }
    String url() const final { return "https://example.test/"_s; }
    bool hasLocalDebugger() const final { return false; }
    void connect(FrontendChannel&, bool, bool) final { }
    void disconnect(FrontendChannel&) final { }
    void dispatchMessageFromRemote(String&&) final { }
};

int main(int argc, char** argv)
{
    if (argc != 2)
        return 1;
    WTF::initializeMainThread();
    JSRemoteInspectorDisableAutoStart();
    JSRemoteInspectorSetInspectionFollowsInternalPolicies(false);
    {
        auto page = adoptRef(*new PageTarget);
        auto other = adoptRef(*new PageTarget);
        page->init();
        other->init();
        if (!page->targetIdentifier() || page->targetIdentifier() == other->targetIdentifier() || page->inspectable() || page->remoteControlAllowed())
            return 1;
        page->setInspectable(true);
        if (!page->inspectable() || !page->remoteControlAllowed())
            return 1;
        page->setInspectable(false);
        if (page->remoteControlAllowed())
            return 1;
    }
    BrowserAgent agent;
    Channel channel;
    auto router = FrontendRouter::create();
    router->connectFrontend(channel);
    auto backend = BackendDispatcher::create(router.copyRef());
    bool initialized = false;
    InspectorAgent inspector(router.get(), backend.get(), [&] { initialized = true; });
    auto object = Protocol::Runtime::RemoteObject::create().setType(Protocol::Runtime::RemoteObject::Type::Number).release();
    auto hints = JSON::Object::create();
    hints->setString("source"_s, "page"_s);
    inspector.inspect(WTF::move(object), WTF::move(hints));
    if (channel.lastEvent)
        return 1;
    backend->dispatch(R"({"id":10,"method":"Inspector.enable"})"_s);
    if (!channel.lastEvent || channel.lastEvent->getString("method"_s) != "Inspector.inspect"_s)
        return 1;
    auto inspected = channel.lastEvent->getObject("params"_s);
    if (inspected->getObject("object"_s)->getString("type"_s) != "number"_s || inspected->getObject("hints"_s)->getString("source"_s) != "page"_s)
        return 1;
    backend->dispatch(R"({"id":11,"method":"Inspector.initialized"})"_s);
    if (!initialized)
        return 1;
    inspector.willDestroyFrontendAndBackend(DisconnectReason::InspectorDestroyed);
    inspector.evaluateForTestInFrontend("runTest()"_s);
    backend->dispatch(R"({"id":12,"method":"Inspector.enable"})"_s);
    if (channel.lastEvent->getString("method"_s) != "Inspector.evaluateForTestInFrontend"_s
        || channel.lastEvent->getObject("params"_s)->getString("script"_s) != "runTest()"_s)
        return 1;
    auto browser = BrowserBackendDispatcher::create(backend.get(), &agent);
    backend->dispatch("{\"id\":42,\"method\":\"Browser.enable\"}"_s);
    if (!agent.enabled || !channel.last || channel.last->getInteger("id"_s) != 42 || !channel.last->getObject("result"_s))
        return 1;

    BrowserFrontendDispatcher frontend(router.get());
    auto ids = JSON::ArrayOf<String>::create();
    ids->addItem("sample"_s);
    frontend.extensionsDisabled(WTF::move(ids));
    if (!channel.last || channel.last->getString("method"_s) != "Browser.extensionsDisabled"_s)
        return 1;
    auto parameters = channel.last->getObject("params"_s);
    auto list = parameters ? parameters->getArray("extensionIds"_s) : nullptr;
    if (!list || list->length() != 1 || list->get(0)->asString() != "sample"_s)
        return 1;
    WorkerTarget worker;
    AgentRegistry agents;
    auto targetAgent = makeUniqueRef<InspectorTargetAgent>(router.get(), backend.get());
    auto& targets = targetAgent.get();
    agents.append(WTF::move(targetAgent));
    agents.didCreateFrontendAndBackend();
    backend->dispatch("{\"id\":2,\"method\":\"Target.setPauseOnStart\",\"params\":{\"pauseOnStart\":true}}"_s);
    targets.targetCreated(worker);
    if (!channel.last || channel.last->getString("method"_s) != "Target.targetCreated"_s || !worker.connected || !worker.isPaused())
        return 1;
    bool resumed = false;
    worker.setResumeCallback([&] { resumed = true; });
    backend->dispatch("{\"id\":3,\"method\":\"Target.resume\",\"params\":{\"targetId\":\"worker-1\"}}"_s);
    if (!resumed || worker.isPaused())
        return 1;
    backend->dispatch("{\"id\":4,\"method\":\"Target.sendMessageToTarget\",\"params\":{\"targetId\":\"worker-1\",\"message\":\"worker command\"}}"_s);
    if (worker.received != "worker command"_s || !channel.last || channel.last->getInteger("id"_s) != 4 || !channel.last->getObject("result"_s))
        return 1;
    targets.sendMessageFromTargetToFrontend(worker.identifier(), "worker reply"_s);
    if (!channel.last || channel.last->getString("method"_s) != "Target.dispatchMessageFromTarget"_s)
        return 1;
    agents.willDestroyFrontendAndBackend(DisconnectReason::InspectorDestroyed);
    if (worker.connected)
        return 1;
    targets.targetDestroyed(worker);
    auto schedulingFrames = ScriptCallStack::create();
    schedulingFrames->append({ "setTimeout"_s, "[native code]"_s, 0, { 0, 0 } });
    schedulingFrames->append({ "schedule"_s, "worker.js"_s, 4, { 5, 2 } });
    auto scheduled = AsyncStackTrace::create(WTF::move(schedulingFrames), false, nullptr);
    scheduled->willDispatchAsyncCall(10);
    Vector<ScriptCallFrame> current;
    current.append(ScriptCallFrame { "callback"_s, "worker.js"_s, 4, { 9, 3 } });
    auto stack = ScriptCallStack::create(WTF::move(current), true, scheduled.ptr());
    ConsoleFrontendDispatcher console(router.get());
    ConsoleMessage message(MessageSource::ConsoleAPI, MessageType::Trace, MessageLevel::Log, "guest callback"_s, stack.copyRef());
    message.printToSystemConsole();
    message.addToFrontend(console);
    if (!channel.last || channel.last->getString("method"_s) != "Console.messageAdded"_s)
        return 1;
    auto event = channel.last->getObject("params"_s);
    auto payload = event ? event->getObject("message"_s) : nullptr;
    if (!payload || payload->getString("text"_s) != "guest callback"_s || payload->getString("type"_s) != "trace"_s
        || payload->getString("url"_s) != "worker.js"_s || payload->getInteger("line"_s) != 9)
        return 1;
    auto messageStack = payload->getObject("stackTrace"_s);
    if (!messageStack)
        return 1;
    auto parent = messageStack->getObject("parentStackTrace"_s);
    auto frames = messageStack->getArray("callFrames"_s);
    auto frame = frames && frames->length() == 1 ? frames->get(0)->asObject() : nullptr;
    if (!frame || frame->getString("functionName"_s) != "callback"_s || frame->getString("scriptId"_s) != "4"_s
        || frame->getInteger("lineNumber"_s) != 9 || frame->getInteger("columnNumber"_s) != 3
        || messageStack->getBoolean("truncated"_s) != true || !parent || parent->getBoolean("topCallFrameIsBoundary"_s) != true)
        return 1;
    auto parentFrames = parent->getArray("callFrames"_s);
    if (!parentFrames || parentFrames->length() != 2 || parentFrames->get(1)->asObject()->getString("functionName"_s) != "schedule"_s)
        return 1;
    scheduled->didDispatchAsyncCall();
    if (!scheduled->isPending())
        return 1;
    scheduled->didCancelAsyncCall();
    ConsoleMessage network(MessageSource::Network, MessageType::Log, MessageLevel::Error, "failed"_s, "worker.js"_s, 4, 2, nullptr, 12);
    ConsoleMessage repeat(MessageSource::Network, MessageType::Log, MessageLevel::Error, "failed"_s, "worker.js"_s, 4, 2, nullptr, 12);
    if (!network.isEqual(&repeat) || network.arguments() || network.globalObject())
        return 1;
    network.incrementCount();
    network.addToFrontend(console);
    auto networkMessage = channel.last->getObject("params"_s)->getObject("message"_s);
    if (networkMessage->getString("networkRequestId"_s) != "0.12"_s || networkMessage->getInteger("repeatCount"_s) != 2)
        return 1;
    InspectorConsoleAgent recording({ router.get(), backend.get(), [] { return true; }, { } });
    auto log = [] {
        return makeUnique<ConsoleMessage>(MessageSource::ConsoleAPI, MessageType::Log, MessageLevel::Log, "before inspection"_s);
    };
    recording.addMessageToConsole(log());
    recording.addMessageToConsole(log());
    backend->dispatch("{\"id\":5,\"method\":\"Console.enable\"}"_s);
    if (!recording.enabled() || !recording.developerExtrasEnabled() || channel.lastEvent->getString("method"_s) != "Console.messageAdded"_s)
        return 1;
    auto replay = channel.lastEvent->getObject("params"_s)->getObject("message"_s);
    if (replay->getString("text"_s) != "before inspection"_s || replay->getInteger("repeatCount"_s) != 2)
        return 1;
    recording.addMessageToConsole(log());
    if (channel.lastEvent->getString("method"_s) != "Console.messageRepeatCountUpdated"_s
        || channel.lastEvent->getObject("params"_s)->getInteger("count"_s) != 3)
        return 1;
    recording.mainFrameNavigated();
    if (channel.lastEvent->getString("method"_s) != "Console.messagesCleared"_s
        || channel.lastEvent->getObject("params"_s)->getString("reason"_s) != "main-frame-navigation"_s)
        return 1;
    recording.willDestroyFrontendAndBackend(DisconnectReason::InspectorDestroyed);
    if (recording.enabled())
        return 1;
    router->disconnectFrontend(channel);

    bool localProtocol = false;
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        std::string_view path = _dyld_get_image_name(index);
        if (path.find("/JavaScriptCore.framework/") != path.npos)
            return 1;
        if (path.ends_with("/libWebInspectorProtocol.dylib"))
            localProtocol = std::filesystem::equivalent(path, std::filesystem::path(argv[1]) / "libWebInspectorProtocol.dylib");
    }
    if (!localProtocol)
        return 1;
    std::puts("Registered remote targets, routed worker commands, replayed console messages and serialized asynchronous stacks without loading JavaScriptCore.");
    return 0;
}
