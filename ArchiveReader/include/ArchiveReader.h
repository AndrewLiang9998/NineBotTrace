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

/* Exact raw extraction, bounded streaming. phase: 0 begin, 1 bytes, 2 end.
 * Archive names are never exposed as filesystem paths. Non-pklg files ignored.
 * Supports USTAR, POSIX local PAX path/size, GNU long names. */
typedef int (*nbt_stream_callback)(int phase, const uint8_t *bytes, size_t count, void *context);
int nbt_stream_pklg(const char *path, nbt_stream_callback callback, void *context);
#ifdef __cplusplus
}
#endif
#endif
