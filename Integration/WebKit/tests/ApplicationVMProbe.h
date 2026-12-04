#pragma once

enum ApplicationVMState {
    ApplicationHasMainVM = 1 << 0,
    ApplicationHasJavaScriptCoreImage = 1 << 1,
    ApplicationMainVMSymbolMissing = 1 << 2,
    ApplicationInterpreterInitialized = 1 << 3,
    ApplicationMeasuredInterpreter = 1 << 4,
    ApplicationJITDisabled = 1 << 5,
    ApplicationHasExecutableAllocator = 1 << 6,
    ApplicationHasForeignEngine = 1 << 7,
    ApplicationHasStructureHeap = 1 << 8,
    ApplicationEngineOptionsFinalized = 1 << 9,
    ApplicationHasAccessFaultHandler = 1 << 10,
    ApplicationCheckedObjectCount = 1 << 11,
};

#ifdef __cplusplus
extern "C" {
#endif
unsigned measureApplicationVMState(void);
#ifdef __cplusplus
}
#endif
