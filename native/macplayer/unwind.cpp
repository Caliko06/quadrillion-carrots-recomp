// Never ask the MSVC unwinder to cross ARM64 Unity frames. Carry the exception
// to the nearest icall, then tail-dispatch il2cpp_raise_exception in its place.
#include <stdint.h>
struct Managed { uint64_t exception, target; };
extern "C" void raise_managed(uint64_t exception, uint64_t target){
    throw Managed{exception,target};
}
extern "C" void call_native(void *,void *);
extern "C" uint64_t guarded_call(void *cpu,void *slot,uint64_t *exception){
    try { call_native(cpu,slot); }
    catch(const Managed &m){ *exception=m.exception; return m.target; }
    return 0;
}
