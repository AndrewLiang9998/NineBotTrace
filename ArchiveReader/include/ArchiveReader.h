#ifndef NBT_ARCHIVE_READER_H
#define NBT_ARCHIVE_READER_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef int (*nbt_pklg_callback)(const uint8_t *, size_t, void *);
// User-selected .tar/.tar.gz only. No extraction to disk. Strict work bounds.
// Return 0 for success; negative for format, IO, budget or callback rejection.
int nbt_visit_pklg(const char *path, nbt_pklg_callback callback, void *context);
#ifdef __cplusplus
}
#endif
#endif
