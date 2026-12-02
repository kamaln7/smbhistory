// A narrow, blocking face over the bundled libsmb2: one encrypted SMB 3 session on one share, opening files
// and folders as they were at a snapshot time, listing folders, and copying files on the server.
//
// A connection is not thread safe: use it from one thread at a time.
// Calls return 0, an NT status from the server, or CSMB2_TRANSPORT when the connection itself failed
// (after which the connection is only good for csmb2_disconnect).
#ifndef CSMB2_H
#define CSMB2_H

#include <stddef.h>
#include <stdint.h>

#define CSMB2_TRANSPORT 0xFFFFFFFFu

typedef struct csmb2 csmb2;

typedef struct {
    uint8_t id[16];
    uint64_t size;
} csmb2_handle;

typedef struct {
    const char *name;
    int is_directory;
    uint64_t size;
    uint64_t file_id;
    // Seconds since 1970.
    double modified, changed, accessed;
} csmb2_entry;

// `host` is a name or a numeric address, "[v6]" in brackets, with an optional ":port".
// `timeout_seconds` bounds the connect and sign-in. Returns NULL on failure with a sentence in `error`.
csmb2 *csmb2_connect(const char *host, const char *share, const char *user, const char *password,
                     int timeout_seconds, char *error, size_t error_size);
void csmb2_disconnect(csmb2 *c);
// What the last failed call said.
const char *csmb2_error(csmb2 *c);

// Opens `path` ("/" separated, "" for the share root) for reading. `snapshot` is the snapshot time as a
// Windows FILETIME, 0 for the live share.
uint32_t csmb2_open(csmb2 *c, const char *path, uint64_t snapshot, int directory, csmb2_handle *out);
uint32_t csmb2_close(csmb2 *c, const csmb2_handle *handle);

// Calls `each` for every entry of the open folder except "." and "..". The name is only valid during the call.
uint32_t csmb2_list(csmb2 *c, const csmb2_handle *directory, void (*each)(void *context, const csmb2_entry *entry), void *context);

// Calls `each` for every named stream of the open file or folder: what a Mac keeps beside the contents (tags,
// extended attributes, the resource fork). Not the contents themselves. `name` is as the server gives it
// (":name:$DATA"): put after a path it opens that stream. It is only valid during the call.
uint32_t csmb2_streams(csmb2 *c, const csmb2_handle *handle, void (*each)(void *context, const char *name, uint64_t size),
                       void *context);

// Copies the open file on the server into a new file `destination` on the live share; fails if it exists,
// unless `replace` is set, as it is for a stream of a file just made.
// `proceed` is asked before each request with the bytes copied so far; returning 0 stops the copy with
// `*stopped` set. A copy that fails or stops leaves a partial `destination` behind for the caller to remove.
uint32_t csmb2_copy(csmb2 *c, const csmb2_handle *source, const char *destination, int replace,
                    int (*proceed)(void *context, uint64_t copied), void *context, int *stopped);

// The rest act on the live share. A name that exists gives the server's "name collision" status, 0xC0000035.
uint32_t csmb2_mkdir(csmb2 *c, const char *path);
// Never replaces `to`.
uint32_t csmb2_rename(csmb2 *c, const char *from, const char *to);
// A folder must be empty.
uint32_t csmb2_remove(csmb2 *c, const char *path, int directory);
// Sets the modification time, in seconds since 1970, and leaves the other times alone.
uint32_t csmb2_set_modified(csmb2 *c, const char *path, int directory, double modified);

#endif
