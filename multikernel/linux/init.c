// SPDX-License-Identifier: GPL-2.0-only
#include <nolibc.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/utsname.h>
#include <sys/wait.h>

static int fail(const char *message)
{
    fprintf(stderr, "FIDEBOOK_GUEST_FAILED %s\n", message);
    return 1;
}

static int run_program(char *const args[])
{
    pid_t child = fork();
    if (child == 0) {
        char *env[] = {NULL};
        execve(args[0], args, env);
        _exit(127);
    }

    int status;
    if (child < 0 || waitpid(child, &status, 0) != child || !WIFEXITED(status))
        return 255;
    return WEXITSTATUS(status);
}

static int run_sample(void)
{
    char *args[] = {"/guest-sample", NULL};
    return run_program(args);
}

/* FBOS, version, operation, sequence, value, 16-byte session ID. */
static int transfer_frame(int fd, unsigned char frame[24], int sending)
{
    size_t offset = 0;
    while (offset < 24) {
        ssize_t n = sending ? write(fd, frame + offset, 24 - offset)
                            : read(fd, frame + offset, 24 - offset);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return -1;
        offset += n;
    }
    return 0;
}

static int broker(void)
{
    if (mount("devtmpfs", "/dev", "devtmpfs", MS_NOSUID | MS_NOEXEC, NULL))
        return fail("broker devtmpfs");
    int fd = -1;
    for (unsigned int attempt = 0; attempt < 50; attempt++) {
        fd = open("/dev/vport0p1", O_RDWR);
        if (fd >= 0 || errno != ENOENT)
            break;
        usleep(20000);
    }
    if (fd < 0)
        return fail("broker virtio port");
    puts("FIDEBOOK_GUEST_BROKER_LISTEN");

    unsigned char frame[24];
    unsigned char session[16];
    for (unsigned char seq = 0; seq < 4; seq++) {
        if (transfer_frame(fd, frame, 0))
            return fail("broker request");
        unsigned char op = seq + 1;
        if (memcmp(frame, "FBOS", 4) || frame[4] != 1 || frame[5] != op ||
            frame[6] != seq || frame[7] != (op == 3) ||
            (seq && memcmp(frame + 8, session, sizeof(session)))) {
            puts("FIDEBOOK_GUEST_BROKER_REJECT");
            return 1;
        }
        if (!seq)
            memcpy(session, frame + 8, sizeof(session));
        frame[5] = 0x80 | op;
        frame[7] = op == 3 ? run_sample() : 0;
        if (transfer_frame(fd, frame, 1))
            return fail("broker reply");
    }
    close(fd);
    return 0;
}

int main(int argc, char **argv)
{
    if (getpid() != 1)
        return fail("expected PID 1");

    if (argc == 2 && !strcmp(argv[1], "inject-panic")) {
        puts("FIDEBOOK_GUEST_FAULT exiting PID 1");
        return 1;
    }

    struct utsname kernel;
    char boot_id[37] = {0};
    if (uname(&kernel) || mount("proc", "/proc", "proc", 0, NULL))
        return fail("kernel identity");

    int fd = open("/proc/sys/kernel/random/boot_id", O_RDONLY);
    if (fd < 0 || read(fd, boot_id, sizeof(boot_id) - 1) != sizeof(boot_id) - 1)
        return fail("boot ID");
    close(fd);

    printf("FIDEBOOK_GUEST_READY pid=1 release=%s boot_id=%s\n", kernel.release, boot_id);

    if (argc == 2 && !strcmp(argv[1], "broker")) {
        if (broker())
            return 1;
    } else if (argc == 2 && !strcmp(argv[1], "alpine")) {
        char *args[] = {"/bin/busybox", "echo", "FIDEBOOK_GUEST_DYNAMIC_ELF_OK", NULL};
        if (run_program(args) != 0)
            return fail("Alpine ELF execution");
    } else {
        if (run_sample() != 42)
            return fail("guest ELF execution");
        puts("FIDEBOOK_GUEST_EXIT code=42");
    }
    reboot(LINUX_REBOOT_CMD_RESTART);
    return fail("reboot");
}
