#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <IOKit/IOKitLib.h>

#define FAN_LIMIT 8

typedef struct {
    char name[5];
    uint32_t type;
    uint32_t size;
    uint8_t flags;
} FanKey;

typedef struct {
    int index;
    FanKey actual, minimum, maximum, target, mode;
    double rpm, min, max, goal, mode_value;
} Fan;

io_connect_t fan_connect(void);
bool fan_key(io_connect_t connection, const char *name, FanKey *key);
bool fan_read(io_connect_t connection, const FanKey *key, double *value);
int fan_list(io_connect_t connection, Fan fans[FAN_LIMIT]);
bool fan_write(io_connect_t connection, const FanKey *key, double value);

// Optional board-specific guard for custom RPM. Unknown boards use maximum boost.
typedef struct { FanKey keys[256]; int count; } DieSensors;
bool fan_find_die_sensors(io_connect_t connection, DieSensors *sensors);
double fan_hottest_die(io_connect_t connection, const DieSensors *sensors);
