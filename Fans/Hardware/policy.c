#include "policy.h"
#include <math.h>
#include <unistd.h>

bool fan_can_boost(Fan f) {
    return f.rpm >= 0 && f.min >= 0 && f.max > f.min && f.max <= 20000 &&
           f.goal >= 0 && f.mode_value == 0 && (f.mode.flags & 0x40) && (f.target.flags & 0x40);
}
bool fan_target(Fan f, int requested, double *target) {
    if (!fan_can_boost(f)) return false;
    *target = requested == 0 ? f.max : requested;
    // Never lower the automatic target or slow a fan already spinning above the request.
    return *target >= f.min && *target <= f.max && *target + 2 >= f.goal &&
           (*target == f.max || *target >= f.rpm);
}
bool fan_temperature_ok(double initial, double current) {
    return initial >= 5 && current >= 5 && current < 82 && current <= initial + 5;
}
bool fan_release(io_connect_t c, Fan *fans, int n, unsigned mask) {
    unsigned remaining = mask, confirmedOnce = 0, heldByFirmware = 0;
    // SMC reads can lag a just-accepted mode write. Send an explicit auto write
    // for every owned fan before accepting two separated automatic observations.
    for (int i = 0; i < n; i++) {
        unsigned bit = 1u << i;
        if (!(mask & bit)) continue;
        double mode;
        if (fan_read(c, &fans[i].mode, &mode) && mode == 3) {
            heldByFirmware |= bit;
            remaining &= ~bit;
        } else {
            fan_write(c, &fans[i].mode, 0);
        }
    }
    for (int attempt = 0; attempt < 10 && remaining; attempt++) {
        usleep(100000);
        for (int i = 0; i < n; i++) {
            unsigned bit = 1u << i;
            if (!(remaining & bit)) continue;
            double mode;
            bool seen = fan_read(c, &fans[i].mode, &mode);
            if (seen && mode == 3) {
                heldByFirmware |= bit;
                remaining &= ~bit;
            } else if (seen && mode == 0) {
                if (confirmedOnce & bit) remaining &= ~bit;
                confirmedOnce |= bit;
            } else {
                confirmedOnce &= ~bit;
                fan_write(c, &fans[i].mode, 0);
            }
        }
    }
    return remaining == 0 && heldByFirmware == 0;
}
