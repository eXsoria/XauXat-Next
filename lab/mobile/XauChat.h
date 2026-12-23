#ifndef XAU_CHAT_V2_H
#define XAU_CHAT_V2_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Synchronous, serialized file I/O. Use a worker queue. All pointers refer to
 * caller-owned buffers valid for the duration of the call only. Input bytes
 * must remain readable and immutable. Output must be exclusively writable.
 * Lengths count bytes, without a trailing NUL. No pointers are retained.
 *
 * Results below zero indicate failure. -1 invalid argument or short buffer,
 * -2 closed handle, -3 busy/full, -4 missing row, -5 unavailable,
 * -6 ambiguous write (close and reopen), -7 already exists.
 * Never retry a failed open as creation or blindly resend an ambiguous write.
 */
enum {
    XAU_V2_KEY_BYTES = 32,
    XAU_V2_SCOPE_BYTES = 48,
    XAU_V2_ROW_CAPACITY = 16401
};

/*
 * Return a positive process-local handle. Set create to 1 only for deliberate
 * creation, 0 to reopen. Supply an absolute UTF-8 path to a private per-chat
 * directory that already exists, with file protection and backup exclusion.
 * key is an independent 32-byte storage key. scope concatenates 16 bytes each
 * for environment, profile and conversation, in this order.
 */
int64_t xau_v2_open(int64_t create, const uint8_t *path, size_t path_len,
                    const uint8_t *key, size_t key_len,
                    const uint8_t *scope, size_t scope_len);

/* Release the writer and key on lock or logout. Success is zero. */
int64_t xau_v2_close(int64_t handle);

/* Success (zero) means queued on disk only. UTF-8, max 13380 encoded JSON bytes. */
int64_t xau_v2_enqueue(int64_t handle, const uint8_t *text, size_t text_len);

/* Number of visible text rows in commit order. */
int64_t xau_v2_count(int64_t handle);

/*
 * Return bytes written for a zero-based index. Output remains unchanged on
 * error. Byte 0 is status, bytes 1..16 are the opaque message identifier,
 * the remainder is UTF-8 text. Direction and ID together identify a row.
 * 0 incoming, 1 queued, 2 sending, 3 uncertain, 4 rejected, 5 accepted,
 * 6 delivered, 7 read.
 */
int64_t xau_v2_read(int64_t handle, int64_t index, uint8_t *out, size_t capacity);

/* Paired direct messages. Only in builds with feature direct.
 * See crates/api/DIRECT.md for the JSON schema and lifecycle. */
int64_t xau_v3_new(const uint8_t *path, size_t path_len,
                   const uint8_t *key, size_t key_len,
                   const uint8_t *scope, size_t scope_len,
                   const uint8_t *config, size_t config_len);
int64_t xau_v3_route(int64_t handle, int64_t path, int64_t port);
int64_t xau_v3_close(int64_t handle);
int64_t xau_v3_call(int64_t handle, const uint8_t *input, size_t input_len,
                    uint8_t *output, size_t capacity);

/* Large private documents only. The callback runs synchronously. Read into
 * bytes for attach_document or write from bytes for document. Return the
 * byte count, zero at EOF or -1 on failure. Never retain pointers or reenter
 * the engine. Discard the private temporary output unless the result is 0. */
typedef int64_t (*xau_document_io)(void *context, uint8_t *bytes, size_t count);
int64_t xau_v3_document(int64_t handle, const uint8_t *input, size_t input_len,
                        void *context, xau_document_io io);

#ifdef __cplusplus
}
#endif
#endif
