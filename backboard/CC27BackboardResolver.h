#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t (*CC27InternAtomFn)(const char *);
typedef void (*CC27AddFilterFn)(uint32_t, const void *);
typedef void (*CC27StopEncodersFn)(void *);

typedef struct CC27ResolvedSymbols {
    CC27InternAtomFn internAtom;
    CC27AddFilterFn addFilter;
    CC27StopEncodersFn stopEncoders;
    const void *gaussianDescriptor;
    const uintptr_t *gaussianVtable;
    const uintptr_t *filterTableSlot;
    int renderSlot;
    int edgeInfoSlot;       // -1 tolerated when another coexisting tweak hooked edgeInfo first
    ptrdiff_t commandBufferOffset;
} CC27ResolvedSymbols;

uintptr_t CC27StripCode(uintptr_t ptr);
uintptr_t CC27StripData(uintptr_t ptr);
void *CC27MakeCallable(uintptr_t ptr);

bool CC27ResolverInit(void);
bool CC27ResolveSymbols(CC27ResolvedSymbols *out, unsigned osMajor);
const char *CC27ResolverLastError(void);

#ifdef __cplusplus
}
#endif
