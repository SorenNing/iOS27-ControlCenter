#pragma once
#include <stdint.h>
#include <stdbool.h>

// Main-thread state of ONE fresh expanded card. Its lifetime is never shared
// with the permanently attached compact controller.
typedef struct {
    uint64_t generation;
    bool active,reading,busy;
} C27SIMSession;
static inline C27SIMSession C27SIMSessionNew(void) {
    return (C27SIMSession){.generation=1,.active=true,.reading=false,.busy=false};
}
static inline uint64_t C27SIMSessionRead(C27SIMSession *s) {
    if (!s->active || s->busy || s->reading) return 0;
    s->reading=true; return ++s->generation;
}
static inline bool C27SIMSessionAcceptRead(C27SIMSession *s,uint64_t token) {
    if (!s->active || !s->reading || !token || token!=s->generation) return false;
    s->reading=false; return true;
}
static inline uint64_t C27SIMSessionAction(C27SIMSession *s) {
    if (!s->active || s->reading || s->busy) return 0;
    s->busy=true; return ++s->generation;
}
static inline bool C27SIMSessionAcceptAction(C27SIMSession *s,uint64_t token) {
    if (!s->active || !s->busy || !token || token!=s->generation) return false;
    s->busy=false; return true;
}
static inline void C27SIMSessionEnd(C27SIMSession *s) {
    s->active=false; s->reading=false; s->busy=false; ++s->generation;
}
