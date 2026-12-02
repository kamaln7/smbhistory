#include "csmb2.h"

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "smb2.h"
#include "libsmb2.h"
#include "libsmb2-raw.h"

struct csmb2 {
    struct smb2_context *smb2;
    int timeout;
};

// One raw request in flight.
struct pending {
    int finished;
    uint32_t status;
    csmb2_handle *opened;
    void (*each)(void *, const csmb2_entry *);
    void (*each_stream)(void *, const char *, uint64_t);
    void *context;
};

csmb2 *csmb2_connect(const char *host, const char *share, const char *user, const char *password,
                     int timeout_seconds, char *error, size_t error_size) {
    struct smb2_context *smb2 = smb2_init_context();
    if (!smb2) {
        snprintf(error, error_size, "Out of memory");
        return NULL;
    }
    smb2_set_authentication(smb2, SMB2_SEC_NTLMSSP);
    smb2_set_security_mode(smb2, SMB2_NEGOTIATE_SIGNING_ENABLED);
    smb2_set_user(smb2, user);
    smb2_set_password(smb2, password);
    // Without a timeout the library gives up on a connect within a second.
    smb2_set_timeout(smb2, timeout_seconds);
    // Sealing is asked for first: a server that requires it is satisfied, and nothing travels in the clear.
    // A server without SMB 3 encryption refuses, and the caller falls back.
    smb2_set_version(smb2, SMB2_VERSION_ANY3);
    smb2_set_seal(smb2, 1);
    if (smb2_connect_share(smb2, host, share, user) != 0) {
        snprintf(error, error_size, "%s", smb2_get_error(smb2));
        smb2_destroy_context(smb2);
        return NULL;
    }
    csmb2 *c = calloc(1, sizeof *c);
    c->smb2 = smb2;
    // Requests get longer than the connect: one copy request moves up to 16 MiB on the server.
    c->timeout = 30;
    smb2_set_timeout(smb2, c->timeout);
    return c;
}

void csmb2_disconnect(csmb2 *c) {
    if (!c) return;
    smb2_disconnect_share(c->smb2);
    smb2_destroy_context(c->smb2);
    free(c);
}

const char *csmb2_error(csmb2 *c) { return smb2_get_error(c->smb2); }

static uint32_t wait_for(csmb2 *c, struct smb2_pdu *pdu, struct pending *p) {
    if (!pdu) return CSMB2_TRANSPORT;
    smb2_queue_pdu(c->smb2, pdu);
    time_t deadline = time(NULL) + c->timeout;
    while (!p->finished) {
        struct pollfd pfd = {.fd = smb2_get_fd(c->smb2), .events = smb2_which_events(c->smb2)};
        int ready = poll(&pfd, 1, 1000);
        if (ready < 0 && errno != EINTR) return CSMB2_TRANSPORT;
        if (ready > 0 && smb2_service(c->smb2, pfd.revents) < 0) return CSMB2_TRANSPORT;
        if (!p->finished && time(NULL) > deadline) return CSMB2_TRANSPORT;
    }
    return p->status;
}

static void create_cb(struct smb2_context *smb2, int status, void *data, void *priv) {
    struct pending *p = priv;
    p->status = (uint32_t)status;
    if (status == 0) {
        struct smb2_create_reply *reply = data;
        memcpy(p->opened->id, reply->file_id, SMB2_FD_SIZE);
        p->opened->size = reply->end_of_file;
    }
    p->finished = 1;
}

static uint32_t open_path(csmb2 *c, const char *path, uint64_t snapshot, int directory, uint32_t access, csmb2_handle *out) {
    char *name = strdup(path);
    for (char *ch = name; *ch; ch++) {
        if (*ch == '/') *ch = '\\';
    }
    // The "TWrp" create context (MS-SMB2 2.2.13.2.7): open the item as of this snapshot time.
    uint8_t twrp[32] = {0};
    twrp[4] = 16;  // name offset
    twrp[6] = 4;   // name length
    twrp[10] = 24; // data offset
    twrp[12] = 8;  // data length
    memcpy(twrp + 16, "TWrp", 4);
    for (int i = 0; i < 8; i++) twrp[24 + i] = (snapshot >> (8 * i)) & 0xff;

    struct smb2_create_request req = {0};
    req.requested_oplock_level = SMB2_OPLOCK_LEVEL_NONE;
    req.impersonation_level = SMB2_IMPERSONATION_IMPERSONATION;
    req.desired_access = access;
    req.share_access = SMB2_FILE_SHARE_READ | SMB2_FILE_SHARE_WRITE | SMB2_FILE_SHARE_DELETE;
    req.create_disposition = SMB2_FILE_OPEN;
    req.create_options = directory ? SMB2_FILE_DIRECTORY_FILE : SMB2_FILE_NON_DIRECTORY_FILE;
    req.name = name;
    if (snapshot) {
        req.create_context = twrp;
        req.create_context_length = sizeof twrp;
    }
    struct pending p = {.opened = out};
    uint32_t status = wait_for(c, smb2_cmd_create_async(c->smb2, &req, create_cb, &p), &p);
    free(name);
    return status;
}

uint32_t csmb2_open(csmb2 *c, const char *path, uint64_t snapshot, int directory, csmb2_handle *out) {
    uint32_t access = (directory ? SMB2_FILE_LIST_DIRECTORY : SMB2_FILE_READ_DATA) | SMB2_FILE_READ_ATTRIBUTES;
    return open_path(c, path, snapshot, directory, access, out);
}

static void status_cb(struct smb2_context *smb2, int status, void *data, void *priv) {
    struct pending *p = priv;
    p->status = (uint32_t)status;
    p->finished = 1;
}

uint32_t csmb2_close(csmb2 *c, const csmb2_handle *handle) {
    struct smb2_close_request req = {0};
    memcpy(req.file_id, handle->id, SMB2_FD_SIZE);
    struct pending p = {0};
    return wait_for(c, smb2_cmd_close_async(c->smb2, &req, status_cb, &p), &p);
}

static double seconds(struct smb2_timeval t) { return (double)t.tv_sec + (double)t.tv_usec / 1e6; }

static void query_cb(struct smb2_context *smb2, int status, void *data, void *priv) {
    struct pending *p = priv;
    p->status = (uint32_t)status;
    p->finished = 1;
    if (status != 0) return;
    struct smb2_query_directory_reply *reply = data;
    uint32_t offset = 0;
    while (offset < reply->output_buffer_length) {
        struct smb2_iovec vec = {.buf = reply->output_buffer + offset, .len = reply->output_buffer_length - offset};
        struct smb2_fileidfulldirectoryinformation info = {0};
        if (smb2_decode_fileidfulldirectoryinformation(smb2, &info, &vec) != 0) {
            p->status = CSMB2_TRANSPORT;
            return;
        }
        if (info.name && strcmp(info.name, ".") != 0 && strcmp(info.name, "..") != 0) {
            csmb2_entry entry = {
                .name = info.name,
                .is_directory = (info.file_attributes & SMB2_FILE_ATTRIBUTE_DIRECTORY) != 0,
                .size = info.end_of_file,
                .file_id = info.file_id,
                .modified = seconds(info.last_write_time),
                .changed = seconds(info.change_time),
                .accessed = seconds(info.last_access_time),
            };
            p->each(p->context, &entry);
        }
        free((void *)info.name);
        if (info.next_entry_offset == 0 || info.next_entry_offset > vec.len) break;
        offset += info.next_entry_offset;
    }
}

uint32_t csmb2_list(csmb2 *c, const csmb2_handle *directory, void (*each)(void *, const csmb2_entry *), void *context) {
    while (1) {
        struct smb2_query_directory_request req = {0};
        req.file_information_class = SMB2_FILE_ID_FULL_DIRECTORY_INFORMATION;
        memcpy(req.file_id, directory->id, SMB2_FD_SIZE);
        req.output_buffer_length = 0xffff;
        req.name = "*";
        struct pending p = {.each = each, .context = context};
        uint32_t status = wait_for(c, smb2_cmd_query_directory_async(c->smb2, &req, query_cb, &p), &p);
        if (status == SMB2_STATUS_NO_MORE_FILES) return 0;
        if (status != 0) return status;
    }
}

static uint32_t result_of(csmb2 *c, int rc);

static void streams_cb(struct smb2_context *smb2, int status, void *data, void *priv) {
    struct pending *p = priv;
    p->status = (uint32_t)status;
    p->finished = 1;
    if (status != 0) return;
    struct smb2_query_info_reply *reply = data;
    // No buffer: nothing but the contents.
    struct smb2_file_stream_info *first = reply->output_buffer;
    if (!first) return;
    for (struct smb2_file_stream_info *info = first;;) {
        if (info->stream_name && strcmp(info->stream_name, "::$DATA") != 0) {
            p->each_stream(p->context, info->stream_name, info->stream_size);
        }
        // The library's offsets are from the first entry of its decoded array.
        if (info->next_entry_offset == 0) break;
        info = (struct smb2_file_stream_info *)((char *)first + info->next_entry_offset);
    }
    smb2_free_data(smb2, first);
}

uint32_t csmb2_streams(csmb2 *c, const csmb2_handle *handle, void (*each)(void *, const char *, uint64_t), void *context) {
    struct smb2_query_info_request req = {0};
    req.info_type = SMB2_0_INFO_FILE;
    req.file_info_class = SMB2_FILE_STREAM_INFORMATION;
    req.output_buffer_length = 0xffff;
    memcpy(req.file_id, handle->id, SMB2_FD_SIZE);
    struct pending p = {.each_stream = each, .context = context};
    return wait_for(c, smb2_cmd_query_info_async(c->smb2, &req, streams_cb, &p), &p);
}

uint32_t csmb2_copy(csmb2 *c, const csmb2_handle *source, const char *destination, int replace,
                    int (*proceed)(void *, uint64_t), void *context, int *stopped) {
    *stopped = 0;
    smb2_file_id id;
    memcpy(id, source->id, SMB2_FD_SIZE);
    // A view of the caller's handle for the library's calls; the caller closes the handle itself. Made without
    // the context so the library does not track it, and freeing it here is all there is to do.
    struct smb2fh *from = smb2_fh_from_file_id(NULL, &id);
    if (!from) return CSMB2_TRANSPORT;
    uint32_t result = 0;
    struct smb2fh *to = smb2_open(c->smb2, destination, O_RDWR | O_CREAT | (replace ? O_TRUNC : O_EXCL));
    struct smb2_srv_copychunk_resume_key key;
    if (!to || smb2_request_resume_key(c->smb2, from, &key) < 0) result = result_of(c, -1);
    // 16 chunks of 1 MiB per request: within the limits every server starts with (MS-SMB2 3.3.3).
    enum { CHUNK = 1 << 20, CHUNKS = 16 };
    uint64_t copied = 0;
    while (result == 0 && copied < source->size) {
        if (!proceed(context, copied)) {
            *stopped = 1;
            break;
        }
        struct smb2_srv_copychunk chunks[CHUNKS];
        uint32_t count = 0;
        uint64_t next = copied;
        while (count < CHUNKS && next < source->size) {
            uint64_t left = source->size - next;
            chunks[count] = (struct smb2_srv_copychunk){
                .source_offset = next, .target_offset = next, .length = left < CHUNK ? (uint32_t)left : CHUNK};
            next += chunks[count].length;
            count++;
        }
        struct smb2_srv_copychunk_reply reply;
        result = result_of(c, smb2_copychunk(c->smb2, SMB2_FSCTL_SRV_COPYCHUNK_WRITE, &key, to, chunks, count, &reply));
        copied = next;
    }
    if (to && smb2_close(c->smb2, to) < 0 && result == 0) result = CSMB2_TRANSPORT;
    free(from);
    return result;
}

// What one of the library's blocking calls came to.
static uint32_t result_of(csmb2 *c, int rc) {
    if (rc >= 0) return 0;
    return smb2_get_nterror(c->smb2) ? (uint32_t)smb2_get_nterror(c->smb2) : CSMB2_TRANSPORT;
}

uint32_t csmb2_mkdir(csmb2 *c, const char *path) { return result_of(c, smb2_mkdir(c->smb2, path)); }

uint32_t csmb2_rename(csmb2 *c, const char *from, const char *to) { return result_of(c, smb2_rename(c->smb2, from, to)); }

uint32_t csmb2_remove(csmb2 *c, const char *path, int directory) {
    return result_of(c, directory ? smb2_rmdir(c->smb2, path) : smb2_unlink(c->smb2, path));
}

uint32_t csmb2_set_modified(csmb2 *c, const char *path, int directory, double modified) {
    csmb2_handle handle;
    uint32_t status = open_path(c, path, 0, directory, SMB2_FILE_WRITE_ATTRIBUTES, &handle);
    if (status != 0) return status;
    // Times left at zero are not changed.
    struct smb2_file_basic_info info = {0};
    // Whole microseconds, as listings report them; rounded, since the double is a hair off.
    long long microseconds = llround(modified * 1e6);
    info.last_write_time.tv_sec = (time_t)(microseconds / 1000000);
    info.last_write_time.tv_usec = (long)(microseconds % 1000000);
    struct smb2_set_info_request req = {0};
    req.info_type = SMB2_0_INFO_FILE;
    req.file_info_class = SMB2_FILE_BASIC_INFORMATION;
    memcpy(req.file_id, handle.id, SMB2_FD_SIZE);
    req.input_data = &info;
    struct pending p = {0};
    status = wait_for(c, smb2_cmd_set_info_async(c->smb2, &req, status_cb, &p), &p);
    uint32_t closed = csmb2_close(c, &handle);
    return status ? status : closed;
}
