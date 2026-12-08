// Exercise the production lease policy and crash watchdog with an in-memory SMC.
// No hardware SMC implementation is linked into this fixture.
#import "../Hardware/smc.h"
static kern_return_t simulatedClose(io_connect_t c) { (void)c; return KERN_SUCCESS; }
#define IOServiceClose simulatedClose
#define main fan_tool_main
#import "../Hardware/main.m"
#undef main
#include <assert.h>

static int writes;
static int mode;
static bool ignoreWrite;
io_connect_t fan_connect(void) { return 1; }
bool fan_key(io_connect_t c, const char *name, FanKey *key) { (void)c; (void)name; (void)key; return false; }
bool fan_read(io_connect_t c, const FanKey *key, double *out) {
    (void)c; assert(!strcmp(key->name, "F0md")); *out = mode; return true;
}
bool fan_write(io_connect_t c, const FanKey *key, double value) {
    (void)c; assert(!strcmp(key->name, "F0md") && value == 0);
    writes++; if (!ignoreWrite) mode = 0; return !ignoreWrite;
}
int fan_list(io_connect_t c, Fan fans[FAN_LIMIT]) {
    (void)c; fans[0] = (Fan){0}; strcpy(fans[0].mode.name, "F0md"); return 1;
}
bool fan_find_die_sensors(io_connect_t c, DieSensors *s) { (void)c; (void)s; return false; }
double fan_hottest_die(io_connect_t c, const DieSensors *s) { (void)c; (void)s; return -1; }

int main(void) {
    ThermalLog thermal = {.before = 70.5, .after = 62.0, .duration = 5.1};
    thermal_sample(&thermal, 0, thermal.before);
    thermal_sample(&thermal, 2.5, -1);
    thermal_sample(&thermal, thermal.duration, thermal.after);
    assert(thermal.valid == 2 && thermal.missing == 1 && thermal.low == 62.0 && thermal.high == 70.5);
    FILE *report = tmpfile(); assert(report);
    thermal_emit(report, &thermal); rewind(report);
    char text[2048] = {0}; assert(fgets(text, sizeof(text), report)); fclose(report);
    assert(strstr(text, "\"start\":70.50") && strstr(text, "\"end\":62.00") && strstr(text, "[/XTools:thermal]"));
    puts("Bounded sensor summary used measured endpoints and excluded failed readings");
    Fan f = (Fan){.rpm = 3500, .min = 2300, .max = 7800, .goal = 3750, .mode_value = 0};
    strcpy(f.mode.name, "F0md"); f.mode.flags = f.target.flags = 0x40;
    double target;
    assert(fan_target(f, 0, &target) && target == 7800);
    assert(fan_target(f, 6000, &target) && target == 6000);
    assert(!fan_target(f, 3000, &target) && !fan_target(f, 7900, &target));
    f.mode_value = 1; assert(!fan_target(f, 0, &target));
    f.mode_value = 3; assert(!fan_target(f, 0, &target));
    assert(fan_temperature_ok(65, 69));
    assert(!fan_temperature_ok(65, 71) && !fan_temperature_ok(79, 82) && !fan_temperature_ok(65, -1));
    writes = 0; mode = 0;
    assert(fan_release(0, &f, 1, 1));
    assert(writes >= 1); // A just-issued manual write can still read back the old automatic mode.
    writes = 0; mode = 1;
    assert(fan_release(0, &f, 1, 1) && mode == 0 && writes >= 1);
    writes = 0; mode = 1; ignoreWrite = true;
    assert(!fan_release(0, &f, 1, 1));
    mode = 3; writes = 0; ignoreWrite = true;
    assert(!fan_release(0, &f, 1, 1) && writes == 0); // firmware-managed is distinct from automatic 0
    ignoreWrite = false; writes = 0; mode = 1;
    int fds[2]; assert(socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0);
    pid_t controller = fork();
    assert(controller >= 0);
    if (controller == 0) {
        close(fds[0]); char ready;
        if (read(fds[1], &ready, 1) != 1 || ready != 'R') _exit(3);
        if (write(fds[1], "0", 1) != 1) _exit(4);
        kill(getpid(), SIGKILL); _exit(5);
    }
    close(fds[1]); assert(watchdog(fds[0]) == 0);
    int status = 0; waitpid(controller, &status, 0); close(fds[0]);
    assert(WIFSIGNALED(status) && WTERMSIG(status) == SIGKILL && mode == 0 && writes >= 1);
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0);
    close(fds[1]);
    signal(SIGPIPE, SIG_IGN); // same disposition installed by production main before watchdog
    mode = 1; writes = 0;
    assert(watchdog(fds[0]) != 0 && writes == 0 && mode == 1);
    close(fds[0]);
    printf("Disconnected watchdog handshake refused before touching hardware\n");
    printf("Controller SIGKILL released its owned fan through the independent watchdog\n");
    printf("Fan target floors, thermal early release, eventual-consistency rollback, rejected writes passed\n");
}
