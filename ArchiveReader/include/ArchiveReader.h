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
/* B49: direct regular .pklg members in non-ZIP64 stored/deflate ZIP archives.
 * Validates CRCs, directory/local-header agreement and non-overlap; no extraction.
 * Discard provisional callbacks if result != 0. Encrypted/ZIP64/nested contents
 * are unsupported; symlink members are not passed to the callback. */
int nbt_stream_zip_pklg(const char *path, nbt_stream_callback callback, void *context);
/* B33: container integrity only. No member contents or names are returned.
 * format: 1 TAR, 2 GZIP/TAR, 3 ZIP (non-ZIP64, stored/deflate).
 * 0 = structurally checked; -1 IO, -2 corrupt, -3 resource/format limit,
 * -4 cancelled. ZIP CRC verified for supported members; TAR has no body CRC.
 */
typedef int (*nbt_cancel_callback)(void *context);
int nbt_stream_pklg_cancel(const char *path, nbt_stream_callback callback, void *context,
                          nbt_cancel_callback cancelled, void *cancel_context);
int nbt_stream_zip_pklg_cancel(const char *path, nbt_stream_callback callback, void *context,
                              nbt_cancel_callback cancelled, void *cancel_context);
int nbt_validate_container(const char *path, int format, uint32_t *members,
                           nbt_cancel_callback cancelled, void *context);
#ifdef __cplusplus
}
#endif
#endif
