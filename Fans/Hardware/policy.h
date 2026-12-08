#pragma once
#include "smc.h"
bool fan_can_boost(Fan f);
bool fan_target(Fan f, int requested, double *target);
bool fan_temperature_ok(double initial, double current);
bool fan_release(io_connect_t c, Fan *fans, int n, unsigned mask);
