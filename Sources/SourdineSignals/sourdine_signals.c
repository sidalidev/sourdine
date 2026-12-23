#include "sourdine_signals.h"

#include <signal.h>
#include <stdint.h>
#include <unistd.h>

static volatile int sourdine_signal_fd = -1;

static void sourdine_on_signal(int signo, siginfo_t *info, void *context) {
    (void)context;
    int32_t record[2] = { signo, info ? (int32_t)info->si_pid : 0 };
    if (sourdine_signal_fd >= 0) {
        // write() is safe in a signal handler.
        ssize_t written = write(sourdine_signal_fd, record, sizeof record);
        (void)written;
    }
}

void sourdine_signals_watch(int fd) {
    sourdine_signal_fd = fd;
    const int signals[] = { SIGTERM, SIGINT, SIGHUP, SIGQUIT };
    for (unsigned i = 0; i < sizeof signals / sizeof signals[0]; i++) {
        struct sigaction action = { 0 };
        action.sa_sigaction = sourdine_on_signal;
        action.sa_flags = SA_SIGINFO | SA_RESTART;
        sigemptyset(&action.sa_mask);
        sigaction(signals[i], &action, NULL);
    }
}
