#include "TorRuntime.h"
#include <feature/api/tor_api.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

const char *xau_tor_version(void) {
    return tor_api_get_provider_version();
}

struct launch {
    tor_main_configuration_t *cfg;
    char *directory;
    char *args[32];
};

static void release_launch(struct launch *job) {
    if (job->cfg) tor_main_configuration_free(job->cfg);
    free(job->directory);
    free(job);
}

static void *run(void *arg) {
    struct launch *job = arg;
    tor_run_main(job->cfg);
    release_launch(job);
    return NULL;
}

int xau_tor_start(const char *directory) {
    static atomic_flag started = ATOMIC_FLAG_INIT;
    if (!directory || *directory != '/' || atomic_flag_test_and_set(&started)) return -1;

    struct launch *job = calloc(1, sizeof(*job));
    if (!job) return -1;
    job->cfg = tor_main_configuration_new();
    job->directory = strdup(directory);
    if (!job->cfg || !job->directory) goto failed;

    // Keep argv and its strings alive through tor_main_configuration_free.
    char *args[] = {
        "tor", "--ignore-missing-torrc", "-f", "/dev/null",
        "--DataDirectory", job->directory,
        "--ClientOnly", "1", "--AvoidDiskWrites", "1",
        "--SocksPort", "127.0.0.1:auto OnionTrafficOnly IsolateSOCKSAuth",
        "--ControlPort", "0", "--DisableNetwork", "1",
        "--Log", "err file /dev/null", NULL
    };
    _Static_assert(sizeof(args) <= sizeof(job->args), "too many Tor arguments");
    memcpy(job->args, args, sizeof(args));
    if (tor_main_configuration_set_command_line(job->cfg,
            (int)(sizeof(args) / sizeof(*args)) - 1, job->args) != 0) goto failed;

    // Socketpair inside the process. No TCP control endpoint, cookie or
    // external controller. Never run two instances in the same process.
    int fd = tor_main_configuration_setup_control_socket(job->cfg);
    if (fd < 0) goto failed;
    pthread_t thread;
    if (pthread_create(&thread, NULL, run, job) != 0) {
        close(fd);
        goto failed;
    }
    pthread_detach(thread);
    return fd;

failed:
    release_launch(job);
    return -1;
}
