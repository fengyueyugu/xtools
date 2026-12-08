#include "smc.h"
#include <math.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    uint32_t code;
    uint8_t version_and_limits[24];
    uint32_t size, type;
    uint8_t attributes, padding[3], result, status, operation, reserved;
    uint32_t index;
    uint8_t bytes[32];
} Message;
_Static_assert(sizeof(Message) == 80 && offsetof(Message, bytes) == 48, "SMC wire format");

static uint32_t code(const char name[4]) {
    return (uint32_t)(uint8_t)name[0] << 24 | (uint32_t)(uint8_t)name[1] << 16 |
           (uint32_t)(uint8_t)name[2] << 8 | (uint8_t)name[3];
}
static bool exchange(io_connect_t c, const Message *request, Message *reply) {
    size_t len = sizeof(*reply);
    memset(reply, 0, len);
    return IOConnectCallStructMethod(c, 2, request, sizeof(*request), reply, &len)
               == KERN_SUCCESS && len == sizeof(*reply) && reply->result == 0;
}
io_connect_t fan_connect(void) {
    io_service_t device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!device) return IO_OBJECT_NULL;
    io_connect_t c = IO_OBJECT_NULL;
    kern_return_t result = IOServiceOpen(device, mach_task_self(), 0, &c);
    IOObjectRelease(device);
    return result == KERN_SUCCESS ? c : IO_OBJECT_NULL;
}
bool fan_key(io_connect_t c, const char *name, FanKey *key) {
    Message request = {.code = code(name), .operation = 9}, reply;
    if (!exchange(c, &request, &reply) || !reply.size || reply.size > sizeof(reply.bytes)) return false;
    *key = (FanKey){.size = reply.size, .type = reply.type, .flags = reply.attributes};
    memcpy(key->name, name, 4);
    return true;
}
bool fan_read(io_connect_t c, const FanKey *key, double *value) {
    Message request = {.code = code(key->name), .operation = 5, .size = key->size}, reply;
    if (!key->size || !exchange(c, &request, &reply)) return false;
    if (key->size == 4 && key->type == code("flt ")) {
        float f; memcpy(&f, reply.bytes, sizeof(f)); *value = f;
    } else if (key->size == 2 && key->type == code("fpe2")) {
        *value = (reply.bytes[0] * 256 + reply.bytes[1]) / 4.0;
    } else if (key->size == 1 && key->type == code("ui8 ")) {
        *value = reply.bytes[0];
    } else { return false; }
    return isfinite(*value);
}
static double property(io_connect_t c, int i, const char *suffix, FanKey *key) {
    char name[5] = {'F', (char)('0' + i), suffix[0], suffix[1], 0};
    double v;
    return fan_key(c, name, key) && fan_read(c, key, &v) ? v : -1;
}
int fan_list(io_connect_t c, Fan fans[FAN_LIMIT]) {
    FanKey number = {0}; double n;
    if (!fan_key(c, "FNum", &number) || !fan_read(c, &number, &n) || n < 0 || n > FAN_LIMIT) return -1;
    for (int i = 0; i < (int)n; i++) {
        Fan *f = &fans[i]; *f = (Fan){.index = i};
        f->rpm = property(c, i, "Ac", &f->actual);
        f->min = property(c, i, "Mn", &f->minimum);
        f->max = property(c, i, "Mx", &f->maximum);
        f->goal = property(c, i, "Tg", &f->target);
        f->mode_value = property(c, i, "md", &f->mode);
        if (f->mode_value < 0) f->mode_value = property(c, i, "Md", &f->mode);
    }
    return (int)n;
}
bool fan_write(io_connect_t c, const FanKey *key, double value) {
    Message request = {.code = code(key->name), .operation = 6, .size = key->size}, reply;
    if (!isfinite(value) || value < 0 || value > 20000) return false;
    if (key->size == 4 && key->type == code("flt ")) {
        float f = (float)value; memcpy(request.bytes, &f, sizeof(f));
    } else if (key->size == 2 && key->type == code("fpe2") && value <= 16383) {
        unsigned n = (unsigned)lround(value * 4);
        request.bytes[0] = n >> 8; request.bytes[1] = n;
    } else if (key->size == 1 && key->type == code("ui8 ") && value <= 1) {
        request.bytes[0] = (uint8_t)value;
    } else { return false; }
    return exchange(c, &request, &reply);
}

#include <sys/sysctl.h>
bool fan_find_die_sensors(io_connect_t c, DieSensors *sensors) {
    *sensors = (DieSensors){0};
    char model[64] = {0}; size_t length = sizeof(model);
    if (sysctlbyname("hw.model", model, &length, NULL, 0) || strcmp(model, "Mac17,7")) return false;
    FanKey total = {0};
    if (!fan_key(c, "#KEY", &total) || total.size != 4) return false;
    Message query = {.code = code("#KEY"), .operation = 5, .size = 4}, reply;
    if (!exchange(c, &query, &reply)) return false;
    uint32_t count = code((char *)reply.bytes);
    if (count > 16384) return false;
    bool cpu = false, gpu = false;
    for (uint32_t i = 0; i < count; i++) {
        Message index = {.operation = 8, .index = i};
        if (!exchange(c, &index, &reply)) return false;
        uint32_t k = reply.code;
        char key[] = {(char)(k >> 24), (char)(k >> 16), (char)(k >> 8), (char)k, 0};
        if (key[0] != 'T' || (key[1] != 'p' && key[1] != 'g')) continue;
        FanKey sensor;
        if (!fan_key(c, key, &sensor) || sensor.type != code("flt ") || sensor.size != 4) continue;
        double value;
        if (!fan_read(c, &sensor, &value)) return false;
        if (value < 5 || value > 125) continue;
        if (sensors->count == 256) return false;
        sensors->keys[sensors->count++] = sensor;
        if (key[1] == 'p') cpu = true; else gpu = true;
    }
    return cpu && gpu;
}
double fan_hottest_die(io_connect_t c, const DieSensors *sensors) {
    double hottest = -1;
    for (int i = 0; i < sensors->count; i++) {
        double value;
        if (!fan_read(c, &sensors->keys[i], &value) || value < 5 || value > 125) return -1;
        if (value > hottest) hottest = value;
    }
    return hottest;
}
