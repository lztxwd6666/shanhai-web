/* Independent HPACK reference for the bounded valid fixture; no networking. */
#include <nghttp2/nghttp2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void check(int ok, const char *reason) {
    if (!ok) {
        fprintf(stderr, "%s\n", reason);
        exit(1);
    }
}

static void deflate(int argc, char **argv) {
    nghttp2_hd_deflater *state;
    check(nghttp2_hd_deflate_new(&state, 4096) == 0, "deflater init");
    for (int i = 2; i < argc; i++) {
        nghttp2_nv fields[16];
        size_t count = 0;
        char *block = argv[i];
        for (char *pair = strtok(block, "\t"); pair; pair = strtok(NULL, "\t")) {
            char *equals = strchr(pair, '=');
            check(equals && count < 16, "positive fixture field");
            *equals = 0;
            fields[count++] = (nghttp2_nv){
                (uint8_t *)pair, (uint8_t *)(equals + 1),
                strlen(pair), strlen(equals + 1), NGHTTP2_NV_FLAG_NONE,
            };
        }
        uint8_t wire[1024];
        ssize_t size = nghttp2_hd_deflate_hd(state, wire, sizeof(wire), fields, count);
        check(size > 0, "deflate positive fixture");
        if (i == 2) {
            check(nghttp2_hd_deflate_get_num_table_entries(state) > 61,
                  "expected an ordinary dynamic table insertion");
        }
        if (i == 3) {
            /* Three known static exact fields precede :authority in this corpus. */
            check(size > 3 && wire[0] == 0x82 && wire[1] == 0x87 && wire[2] == 0x84
                  && wire[3] >= 0xbe && wire[3] < 0xff, "expected dynamic reference");
            const nghttp2_nv *entry = nghttp2_hd_deflate_get_table_entry(state, wire[3] & 127);
            check(entry && entry->namelen == sizeof(":authority") - 1
                  && memcmp(entry->name, ":authority", entry->namelen) == 0
                  && entry->valuelen == sizeof("catalog.example") - 1
                  && memcmp(entry->value, "catalog.example", entry->valuelen) == 0,
                  "dynamic reference does not resolve to the preceding catalog authority");
        }
        for (ssize_t j = 0; j < size; j++) printf("%02x", wire[j]);
        putchar('\n');
    }
    nghttp2_hd_deflate_del(state);
}

static void inflate(int argc, char **argv) {
    nghttp2_hd_inflater *state;
    check(nghttp2_hd_inflate_new(&state) == 0, "inflater init");
    for (int i = 2; i < argc; i++) {
        uint8_t wire[1024];
        const size_t size = strlen(argv[i]) / 2;
        check(size <= sizeof(wire), "fixture header block bound");
        for (size_t j = 0; j < size; j++) {
            unsigned byte;
            check(sscanf(argv[i] + j * 2, "%2x", &byte) == 1, "fixture hex");
            wire[j] = (uint8_t)byte;
        }
        size_t offset = 0;
        const char *separator = "";
        for (;;) {
            nghttp2_nv field;
            int flags;
            ssize_t used = nghttp2_hd_inflate_hd2(state, &field, &flags,
                                                 wire + offset, size - offset, 1);
            check(used >= 0 && (size_t)used <= size - offset, "inflate positive fixture");
            offset += (size_t)used;
            if (flags & NGHTTP2_HD_INFLATE_EMIT) {
                printf("%s%.*s=%.*s", separator, (int)field.namelen, field.name,
                       (int)field.valuelen, field.value);
                separator = "\t";
            }
            if (flags & NGHTTP2_HD_INFLATE_FINAL) break;
            check(used > 0 || (flags & NGHTTP2_HD_INFLATE_EMIT), "inflater made no progress");
        }
        check(offset == size && nghttp2_hd_inflate_end_headers(state) == 0, "finish positive block");
        putchar('\n');
    }
    nghttp2_hd_inflate_del(state);
}

int main(int argc, char **argv) {
    check(argc == 6, "exactly four positive fixture blocks required");
    if (strcmp(argv[1], "encode") == 0) deflate(argc, argv);
    else if (strcmp(argv[1], "decode") == 0) inflate(argc, argv);
    else check(0, "expected encode or decode");
    return 0;
}
