/* Replaces winecrt0 for a mingw-linked Wine PE half: resolves ntdll's unix call
 * dispatcher and loads lsteamclient.so by name, so no builtin signature is needed. */
#include <stdarg.h>
#include "ntstatus.h"
#define WIN32_NO_STATUS
#include "windef.h"
#include "winbase.h"
#include "winternl.h"
#include "wine/unixlib.h"
#undef __wine_unix_call_dispatcher
NTSTATUS (WINAPI *__wine_unix_call_dispatcher)( unixlib_handle_t, unsigned int, void * );
unixlib_handle_t __wine_unixlib_handle;
/* ntdll's x64 syscall thunks first test KUSER_SHARED_DATA+0x308 (0x7ffe0308), which
 * macOS arm64 cannot map below 4 GB, so issue the same syscall without that test.
 * The number is read from the thunk: mov r10,rcx; mov eax,imm32. */
DWORD query_vm_nr;
extern NTSTATUS query_vm( HANDLE, const void *, int, void *, SIZE_T, SIZE_T * );
__asm__( ".text\n.globl query_vm\nquery_vm:\n\tmovq %rcx,%r10\n\tmovl query_vm_nr(%rip),%eax\n\tsyscall\n\tret" );
NTSTATUS WINAPI __wine_init_unix_call(void)
{
    UINT64 res[2] = {0};
    UNICODE_STRING name;
    NTSTATUS status;
    const BYTE *thunk;
    void **disp = (void **)GetProcAddress( GetModuleHandleW( L"ntdll.dll" ), "__wine_unix_call_dispatcher" );
    if (!disp) return STATUS_ENTRYPOINT_NOT_FOUND;
    __wine_unix_call_dispatcher = *disp;
    thunk = (const BYTE *)GetProcAddress( GetModuleHandleW( L"ntdll.dll" ), "NtQueryVirtualMemory" );
    if (memcmp( thunk, "\x4c\x8b\xd1\xb8", 4 )) return STATUS_INVALID_IMAGE_FORMAT;
    query_vm_nr = *(const DWORD *)(thunk + 4);
    RtlInitUnicodeString( &name, L"lsteamclient.so" );
    status = query_vm( GetCurrentProcess(), &name, MemoryWineLoadUnixLibByName, res, sizeof(res), NULL );
    if (!status) __wine_unixlib_handle = res[1];
    return status;
}
/* lsteamclient places interface vtables at the start of steamclient64.dll's .data. Here
 * that module is lsteamclient itself, so build-pe.sh points it at this section instead. */
__attribute__((section(".vtmem"), used)) BYTE vtable_memory[0x40000] = {1};
