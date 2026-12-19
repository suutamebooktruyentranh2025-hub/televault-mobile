#include <stddef.h>

extern int td_create_client_id(void);
extern void td_send(int client_id, const char *request);
extern const char *td_receive(double timeout);
extern const char *td_execute(const char *request);

// Retain C FFI entry points so release dead-code stripping cannot remove them
// when Dart looks them up dynamically via DynamicLibrary.process().
__attribute__((used))
static const void *const kTeleVaultTdlibExportedSymbols[] = {
    (const void *)&td_create_client_id,
    (const void *)&td_send,
    (const void *)&td_receive,
    (const void *)&td_execute,
};
