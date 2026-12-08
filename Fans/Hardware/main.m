#import <Foundation/Foundation.h>
#include "policy.h"
#include "thermal-log.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t stopping;
static void interrupt(int signalNumber) { (void)signalNumber; stopping = 1; }
static int fail(const char *message) { fprintf(stderr, "%s\n", message); return 1; }
static bool integer(const char *text, long lo, long hi, long *out) {
    char *end;
    errno = 0;
    long value = strtol(text, &end, 10);
    if (!*text || *end || errno || value < lo || value > hi) return false;
    *out = value; return true;
}
static bool customBoard(void) {
    size_t size = 64; char model[64];
    return sysctlbyname("hw.model", model, &size, NULL, 0) == 0 && !strcmp(model, "Mac17,7");
}
static int telemetry(bool stream) {
    io_connect_t c = fan_connect();
    if (!c) return fail("无法连接 AppleSMC");
    char model[64] = {0}; size_t size = sizeof(model);
    if (sysctlbyname("hw.model", model, &size, NULL, 0) || !model[0] ||
        strspn(model, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789,.-") != strlen(model))
        strlcpy(model, "unknown", sizeof(model));
    DieSensors die = {0};
    bool hasSensors = fan_find_die_sensors(c, &die);
    struct pollfd control = {.fd = STDIN_FILENO, .events = POLLIN};
    do {
        Fan fans[FAN_LIMIT];
        int n = fan_list(c, fans);
        if (n < 0) { IOServiceClose(c); return fail("此设备未提供可识别的风扇数据"); }
        printf("{\"model\":\"%s\",\"custom\":%s,\"fans\":[", model, customBoard() ? "true" : "false");
        for (int i = 0; i < n; i++) {
            Fan f = fans[i];
            printf("%s{\"id\":%d,\"rpm\":%.0f,\"minimum\":%.0f,\"maximum\":%.0f,\"target\":%.0f,\"mode\":%.0f,\"writable\":%s}",
                i ? "," : "", i, f.rpm, f.min, f.max, f.goal, f.mode_value,
                (f.mode.flags & 0x40) && (f.target.flags & 0x40) ? "true" : "false");
        }
        const double temperature = hasSensors ? fan_hottest_die(c, &die) : -1;
        printf("],\"sensorCount\":%d,\"temperature\":", hasSensors ? die.count : 0);
        thermal_number(stdout, temperature);
        puts("}"); fflush(stdout);
    } while (stream && poll(&control, 1, 2500) == 0);
    IOServiceClose(c); return 0;
}

typedef struct {
    io_connect_t smc, power;
    Fan fans[FAN_LIMIT];
    int count;
    unsigned touched;
    bool sleep;
} Lease;

static void powerChanged(void *context, io_service_t service, natural_t message, void *token) {
    (void)service;
    Lease *lease = context;
    if (message == kIOMessageSystemWillSleep) {
        lease->sleep = true;
        fan_release(lease->smc, lease->fans, lease->count, lease->touched);
    }
    if (message == kIOMessageSystemWillSleep || message == kIOMessageCanSystemSleep)
        IOAllowPowerChange(lease->power, (long)token);
}

// Once the independent watchdog has been exec'd, both root executables are mapped
// and the verified snapshot is no longer needed. Retire only our exact private
// staging layout. Directly launched developer or installed binaries never match.
static void retireSnapshot(void) {
    static const char prefix[] = "/private/var/run/local.xtools.fan-snapshots/lease.";
    char path[PATH_MAX];
    uint32_t size = sizeof(path);
    if (geteuid() != 0 || _NSGetExecutablePath(path, &size) ||
        strncmp(path, prefix, sizeof(prefix) - 1)) return;
    char *suffix = path + sizeof(prefix) - 1;
    if (strlen(suffix) != 12 || strcmp(suffix + 8, "/fan")) return;
    for (int i = 0; i < 8; i++) {
        char c = suffix[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) return;
    }
    suffix[8] = '\0';
    int dir = open(path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat info;
    if (dir >= 0 && fstat(dir, &info) == 0 && info.st_uid == 0 &&
        (info.st_mode & 0777) == 0700 && unlinkat(dir, "fan", 0) == 0) (void)rmdir(path);
    if (dir >= 0) close(dir);
}

// A second process holds the same root-owned lock and restores auto if the controller
// exits abnormally. Its only input is an inherited anonymous pipe.
static int watchdog(int input) {
    unsigned mask = 0;
    if (write(input, "R", 1) != 1) return 1;
    char item;
    for (;;) {
        ssize_t n = read(input, &item, 1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        if (item == 'd') return 0;
        if (item >= '0' && item < '0' + FAN_LIMIT) mask |= 1u << (item - '0');
    }
    if (!mask) return 0;
    io_connect_t c = fan_connect();
    if (!c) return 1;
    Fan fans[FAN_LIMIT]; int n = fan_list(c, fans);
    bool ok = n > 0 && fan_release(c, fans, n, mask);
    IOServiceClose(c); return ok ? 0 : 1;
}

static pid_t startWatch(int *writer) {
    int fds[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, fds)) return -1;
    char path[PATH_MAX], descriptor[24];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size)) { close(fds[0]); close(fds[1]); return -1; }
    snprintf(descriptor, sizeof(descriptor), "%d", fds[0]);
    pid_t child = fork();
    if (!child) {
        close(fds[1]);
        execl(path, path, "watch", descriptor, NULL); _exit(127);
    }
    close(fds[0]);
    if (child < 0) { close(fds[1]); return -1; }
    struct pollfd ready = {.fd = fds[1], .events = POLLIN}; char token = 0;
    if (poll(&ready, 1, 2000) != 1 || read(fds[1], &token, 1) != 1 || token != 'R') {
        close(fds[1]); kill(child, SIGTERM); waitpid(child, NULL, 0); return -1;
    }
    *writer = fds[1];
    return child;
}

static bool keeperInfo(pid_t pid, struct proc_bsdinfo *out) {
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, out, sizeof(*out)) == sizeof(*out) &&
           out->pbi_status != SZOMB;
}
static bool sameKeeper(pid_t pid, struct proc_bsdinfo first) {
    struct proc_bsdinfo now;
    return keeperInfo(pid, &now) && now.pbi_start_tvsec == first.pbi_start_tvsec &&
           now.pbi_start_tvusec == first.pbi_start_tvusec;
}

static int control(bool automatic, int index, int rpm, int duration, pid_t keeper) {
    if (geteuid() != 0) return fail("更改风扇需要管理员授权");
    // This descriptor remains held by both controller and crash watchdog.
    int lock = open("/private/var/run/local.xtools.fan.lock", O_CREAT | O_RDWR | O_NOFOLLOW, 0600);
    struct stat info;
    if (lock < 0 || fstat(lock, &info) || !S_ISREG(info.st_mode) || info.st_uid != 0 ||
        flock(lock, LOCK_EX | LOCK_NB)) return fail("另一项风扇操作正在进行");
    Lease lease = {0};
    lease.smc = fan_connect();
    if (!lease.smc) return fail("无法连接 AppleSMC");
    lease.count = fan_list(lease.smc, lease.fans);
    if (lease.count < 1 || index >= lease.count) return fail("目标风扇不可用");
    unsigned mask = index < 0 ? (1u << lease.count) - 1 : 1u << index;
    if (automatic) {
        if (!fan_release(lease.smc, lease.fans, lease.count, mask)) return fail("固件未确认恢复自动控制");
        puts("已确认系统自动控制 [XTools:restored=0]"); return 0;
    }
    double targets[FAN_LIMIT] = {0};
    for (int i = 0; i < lease.count; i++) {
        if ((mask & (1u << i)) && !fan_target(lease.fans[i], rpm, &targets[i]))
            return fail("请选择高于当前系统需求的转速，并先确认风扇处于自动模式");
    }
    DieSensors sensors = {0};
    const bool hasSensors = fan_find_die_sensors(lease.smc, &sensors);
    double initial = hasSensors ? fan_hottest_die(lease.smc, &sensors) : -1;
    if (rpm) {
        if (!hasSensors) return fail("此设备的温度传感器不支持自定义目标");
        if (!fan_temperature_ok(initial, initial) || NSProcessInfo.processInfo.thermalState != NSProcessInfoThermalStateNominal)
            return fail("当前热负载较高，请使用最高转速或系统自动控制");
    }
    struct proc_bsdinfo owner;
    if (!keeperInfo(keeper, &owner)) return fail("操作已取消");
    IONotificationPortRef port = NULL; io_object_t notifier = 0;
    lease.power = IORegisterForSystemPower(&lease, &port, powerChanged, &notifier);
    if (!lease.power || !port) return fail("无法注册睡眠恢复保护");
    CFRunLoopAddSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    signal(SIGINT, interrupt); signal(SIGHUP, interrupt); signal(SIGTERM, interrupt);
    int pipe = -1; pid_t guard = startWatch(&pipe);
    if (guard < 0) return fail("无法启动恢复保护");
    const char *error = NULL, *reason = "增强散热结束，已恢复系统自动控制";
    bool verified = false;
    const double traceBegin = NSProcessInfo.processInfo.systemUptime;
    const double cadence = fmax(2.5, duration / 40.0);
    ThermalLog thermal = {.before = hasSensors ? fan_hottest_die(lease.smc, &sensors) : -1, .after = -1, .nextSample = cadence};
    thermal_sample(&thermal, 0, thermal.before);
    if (rpm && (!fan_temperature_ok(initial, thermal.before) ||
                NSProcessInfo.processInfo.thermalState != NSProcessInfoThermalStateNominal))
        error = "写入前温度读数异常或热负载升高，已取消增强";
    for (int i = 0; !error && i < lease.count; i++) {
        if (!(mask & (1u << i))) continue;
        char tag = (char)('0' + i);
        if (stopping || !sameKeeper(keeper, owner) || write(pipe, &tag, 1) != 1) { error = "恢复保护失效"; break; }
        lease.touched |= 1u << i;
        if (!fan_write(lease.smc, &lease.fans[i].mode, 1) ||
            !fan_write(lease.smc, &lease.fans[i].target, targets[i])) {
            error = "固件拒绝风扇控制请求"; break;
        }
    }
    double begin = NSProcessInfo.processInfo.systemUptime;
    while (!error && !lease.sleep && !stopping && sameKeeper(keeper, owner)) {
        if (waitpid(guard, NULL, WNOHANG) == guard) { error = "恢复保护已退出"; guard = 0; break; }
        double age = NSProcessInfo.processInfo.systemUptime - begin;
        if (age >= duration) break;
        double elapsed = NSProcessInfo.processInfo.systemUptime - traceBegin;
        bool due = hasSensors && elapsed >= thermal.nextSample;
        double current = (rpm || due) ? fan_hottest_die(lease.smc, &sensors) : -1;
        bool hot = rpm && (!fan_temperature_ok(initial, current) ||
                           NSProcessInfo.processInfo.thermalState != NSProcessInfoThermalStateNominal);
        if (due || hot) {
            thermal_sample(&thermal, elapsed, current);
            thermal.nextSample = elapsed + cadence;
        } else if (rpm) {
            thermal_accumulate(&thermal, current);
        }
        if (hot) {
            reason = "检测到温度变化，已提前交还系统控制"; break;
        }
        bool stable = true;
        for (int i = 0; i < lease.count; i++) {
            if (!(mask & (1u << i))) continue;
            double mode, actualTarget;
            if (!fan_read(lease.smc, &lease.fans[i].mode, &mode) ||
                !fan_read(lease.smc, &lease.fans[i].target, &actualTarget) ||
                mode != 1 || fabs(actualTarget - targets[i]) > 80) stable = false;
        }
        if (stable) verified = true;
        if (!stable && (verified || age > 3)) { error = "固件未保持所选目标，已结束控制"; break; }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
    }
    bool restored = fan_release(lease.smc, lease.fans, lease.count, lease.touched);
    if (restored && guard > 0) { char done = 'd'; (void)write(pipe, &done, 1); }
    close(pipe);
    if (guard > 0) {
        int status;
        if (waitpid(guard, &status, 0) == guard && WIFEXITED(status) && WEXITSTATUS(status) == 0) restored = true;
    }
    if (verified && hasSensors) {
        thermal.duration = NSProcessInfo.processInfo.systemUptime - traceBegin;
        thermal.after = fan_hottest_die(lease.smc, &sensors);
        thermal_sample(&thermal, thermal.duration, thermal.after);
        thermal_emit((restored && !error) ? stdout : stderr, &thermal);
    }
    IODeregisterForSystemPower(&notifier); IOServiceClose(lease.power);
    CFRunLoopRemoveSource(CFRunLoopGetCurrent(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    IONotificationPortDestroy(port); IOServiceClose(lease.smc); close(lock);
    if (!restored) return fail("系统自动模式恢复未获确认，请点击「恢复系统自动」并检查转速");
    if (error) {
        if (lease.touched == mask) {
            fprintf(stderr, "%s；已确认恢复系统自动。 [XTools:restored=0]\n", error);
            return 1;
        }
        return fail(error);
    }
    printf("%s [XTools:restored=0]\n", reason);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        if (argc == 2 && !strcmp(argv[1], "keeper")) {
            char ignored; while (read(STDIN_FILENO, &ignored, 1) > 0) {}
            return 0;
        }
        if (argc == 2 && !strcmp(argv[1], "read")) return telemetry(false);
        if (argc == 2 && !strcmp(argv[1], "monitor")) return telemetry(true);
        long id, rpm, seconds, parent, fd;
        if (argc == 3 && !strcmp(argv[1], "watch") && geteuid() == 0 && integer(argv[2], 0, INT_MAX, &fd)) {
            retireSnapshot();
            return watchdog((int)fd);
        }
        if (argc == 3 && !strcmp(argv[1], "auto") && integer(argv[2], -1, FAN_LIMIT - 1, &id)) {
            retireSnapshot();
            return control(true, (int)id, 0, 0, 0);
        }
        if (argc == 6 && !strcmp(argv[1], "boost") && integer(argv[2], -1, FAN_LIMIT - 1, &id) &&
            integer(argv[3], 0, 20000, &rpm) && integer(argv[4], 10, 1800, &seconds) &&
            integer(argv[5], 2, INT_MAX, &parent))
            return control(false, (int)id, (int)rpm, (int)seconds, (pid_t)parent);
        return fail("无效的风扇操作");
    }
}
