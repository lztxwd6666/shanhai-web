/* One bounded serial HTTP/2 and HTTP/3 observation, run by h23_paired_latency.py. */
#define _POSIX_C_SOURCE 200809L
#include <curl/curl.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define GAP_NS INT64_C(50000000)
#define SECOND_NS INT64_C(1000000000)

struct sample {
    int64_t sent;
    unsigned sends;
    size_t used;
    char body[64];
};

static void require(int condition, const char *reason) {
    if (!condition) {
        fprintf(stderr, "%s\n", reason);
        exit(1);
    }
}

static int64_t monotonic(void) {
    struct timespec time;
    require(clock_gettime(CLOCK_MONOTONIC, &time) == 0, "monotonic clock failed");
    return (int64_t)time.tv_sec * SECOND_NS + time.tv_nsec;
}

static void gate(int64_t previous) {
    if (!previous) return;
    int64_t target = previous + GAP_NS;
    struct timespec at = {target / SECOND_NS, target % SECOND_NS};
    int status;
    do {
        status = clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &at, NULL);
    } while (status == EINTR);
    require(status == 0, "monotonic pacing failed");
}

static int debug(CURL *easy, curl_infotype type, char *data, size_t len, void *context) {
    (void)easy; (void)data; (void)len;
    struct sample *sample = context;
    if (type == CURLINFO_HEADER_OUT) {
        sample->sent = monotonic();
        sample->sends++;
    }
    return 0;
}

static size_t write_body(char *data, size_t size, size_t count, void *context) {
    struct sample *sample = context;
    size_t bytes = size * count;
    if (bytes > sizeof(sample->body) - sample->used) return 0;
    memcpy(sample->body + sample->used, data, bytes);
    sample->used += bytes;
    return bytes;
}

#define OPT(handle, name, value) require(curl_easy_setopt(handle, name, value) == CURLE_OK, #name)
#define INFO(handle, name, dest) require(curl_easy_getinfo(handle, name, dest) == CURLE_OK, #name)

int main(int argc, char **argv) {
    require(argc == 4, "expected verified URL, CA bundle and loopback resolution");
    require(curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK, "libcurl init failed");
    const curl_version_info_data *runtime = curl_version_info(CURLVERSION_NOW);
    require((runtime->features & CURL_VERSION_HTTP2) &&
            (runtime->features & CURL_VERSION_HTTP3), "libcurl needs both HTTP/2 and HTTP/3");
    puts(curl_version());
    struct curl_slist *resolve = curl_slist_append(NULL, argv[3]);
    require(resolve != NULL, "cannot configure owned loopback resolution");
    CURL *handles[2] = {curl_easy_init(), curl_easy_init()};
    struct sample samples[2] = {{0}, {0}};
    curl_off_t original_id[2] = {-1, -1};
    for (unsigned i = 0; i < 2; i++) {
        CURL *easy = handles[i];
        require(easy != NULL, "cannot create transfer handle");
        OPT(easy, CURLOPT_URL, argv[1]);
        OPT(easy, CURLOPT_NOPROXY, "*");
        OPT(easy, CURLOPT_PROTOCOLS_STR, "https");
        OPT(easy, CURLOPT_RESOLVE, resolve);
        OPT(easy, CURLOPT_CAINFO, argv[2]);
        OPT(easy, CURLOPT_SSL_VERIFYPEER, 1L);
        OPT(easy, CURLOPT_SSL_VERIFYHOST, 2L);
        OPT(easy, CURLOPT_SSLVERSION, CURL_SSLVERSION_TLSv1_3);
        OPT(easy, CURLOPT_TIMEOUT_MS, 4000L);
        OPT(easy, CURLOPT_HTTP_VERSION, i == 0 ? CURL_HTTP_VERSION_2TLS : CURL_HTTP_VERSION_3ONLY);
        OPT(easy, CURLOPT_VERBOSE, 1L);
        OPT(easy, CURLOPT_DEBUGFUNCTION, debug);
        OPT(easy, CURLOPT_DEBUGDATA, &samples[i]);
        OPT(easy, CURLOPT_WRITEFUNCTION, write_body);
        OPT(easy, CURLOPT_WRITEDATA, &samples[i]);
    }
    int64_t previous = 0;
    static const char expected[] = "hello from the same origin";
    for (unsigned transfer = 0; transfer < 18; transfer++) {
        unsigned i = transfer < 2 ? transfer : ((transfer - 2) % 2) ^ (((transfer - 2) / 2) % 2);
        CURL *easy = handles[i];
        struct sample *sample = &samples[i];
        memset(sample, 0, sizeof(*sample));
        gate(previous);
        CURLcode result = curl_easy_perform(easy);
        int64_t finished = monotonic();
        require(result == CURLE_OK, curl_easy_strerror(result));
        long protocol, status, verified, connections;
        curl_off_t id;
        INFO(easy, CURLINFO_HTTP_VERSION, &protocol);
        INFO(easy, CURLINFO_RESPONSE_CODE, &status);
        INFO(easy, CURLINFO_SSL_VERIFYRESULT, &verified);
        INFO(easy, CURLINFO_NUM_CONNECTS, &connections);
        INFO(easy, CURLINFO_CONN_ID, &id);
        require(protocol == (i == 0 ? CURL_HTTP_VERSION_2_0 : CURL_HTTP_VERSION_3)
                && status == 200 && verified == 0, "unexpected protocol/status/verification");
        require(sample->used == sizeof(expected) - 1 &&
                memcmp(sample->body, expected, sizeof(expected) - 1) == 0, "wrong response body");
        require(sample->sends == 1 && sample->sent < finished, "expected one request header send");
        int64_t gap = previous ? sample->sent - previous : 0;
        require(!previous || gap >= GAP_NS, "actual send gap below 50 ms");
        previous = sample->sent;
        if (transfer < 2) {
            require(connections == 1 && id >= 0, "warm-up did not open a single connection");
            original_id[i] = id;
        } else {
            require(connections == 0 && id == original_id[i], "timed connection did not stay reused");
        }
        printf("%u %lld %lld %lld\n", i + 2, (long long)id,
               (long long)gap, (long long)(finished - sample->sent));
    }
    curl_easy_cleanup(handles[0]);
    curl_easy_cleanup(handles[1]);
    curl_slist_free_all(resolve);
    curl_global_cleanup();
    return 0;
}
