/* SPDX-License-Identifier: AGPL-3.0-only */

static pid_t rvf_power_guard;
static int rvf_power_held;
static unsigned rvf_power_before;

static int rvf_idle_deadlines(double due[2], unsigned *protection);

static int rvf_power_release(void) {
    if (!rvf_power_guard) return 1;
    rvf_power_held = 0;
    kill(rvf_power_guard, SIGTERM);
    unsigned long long deadline = monotime() + 7000;
    for (;;) {
        int status;
        pid_t ended = waitpid(rvf_power_guard, &status, WNOHANG);
        if (ended == rvf_power_guard) {
            rvf_power_guard = 0;
            if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) return 0;
            unsigned long long verify_until = monotime() + 1800;
            do {
                double due[2];
                unsigned protection;
                if (!nxl_rvf_process(native.camera, native.camera_tick, NXL_RVF_UI_CAMERA)) return 1;
                if (rvf_idle_deadlines(due, &protection) && protection == rvf_power_before) return 1;
                poll(NULL, 0, 100);
            } while (monotime() < verify_until);
            return 0;
        }
        if ((ended < 0 && errno != EINTR) || monotime() >= deadline) return 0;
        poll(NULL, 0, 60);
    }
}

static int rvf_power_acquire(void) {
    if (rvf_power_guard) return 0;
    double before[2];
    if (!rvf_idle_deadlines(before, &rvf_power_before)) return 0;
    int lock = open(WIFI_TMP "/rvf-power.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    if (lock < 0) return 0;
    struct stat status;
    int channel[2];
    if (fstat(lock, &status) || !S_ISREG(status.st_mode) || flock(lock, LOCK_EX | LOCK_NB) || pipe2(channel, O_CLOEXEC)) {
        close(lock);
        return 0;
    }
    char pid[24], tick[24], camera[24], camera_tick[24];
    snprintf(pid, sizeof pid, "%ld", (long)native.pid);
    snprintf(tick, sizeof tick, "%llu", (unsigned long long)native.tick);
    snprintf(camera, sizeof camera, "%ld", (long)native.camera);
    snprintf(camera_tick, sizeof camera_tick, "%llu", (unsigned long long)native.camera_tick);
    pid_t child = fork();
    if (!child) {
        close(channel[0]);
        if (dup2(channel[1], STDOUT_FILENO) < 0) _exit(127);
        close(channel[1]);
        execl("/bin/sh", "sh", "-c", rvf_power_guard_script, "nx500-rvf-power", pid, tick,
              camera, camera_tick, rvf_power_before ? "1" : "0", (char *)NULL);
        _exit(127);
    }
    close(channel[1]);
    close(lock);
    int active = 0;
    if (child > 1) {
        rvf_power_guard = child;
        struct pollfd ready = {.fd = channel[0], .events = POLLIN};
        char reply[8];
        active = poll(&ready, 1, 6000) > 0 && (ready.revents & POLLIN) &&
                 read(channel[0], reply, sizeof reply) == 7 && !memcmp(reply, "ACTIVE\n", 7);
    }
    close(channel[0]);
    if (active) {
        unsigned long long verify_until = monotime() + 1600;
        do {
            double due[2];
            unsigned protection;
            if (rvf_idle_deadlines(due, &protection) && protection && due[0] == 0.0 && due[1] == 0.0) {
                rvf_power_held = 1;
                return 1;
            }
            poll(NULL, 0, 80);
        } while (!stopping && monotime() < verify_until);
    }
    (void)rvf_power_release();
    return 0;
}
