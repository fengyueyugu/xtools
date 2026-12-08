#pragma once
#include <math.h>
#include <stdbool.h>
#include <stdio.h>

// A bounded trace, measured with the same identified sensor set throughout the lease.
#define THERMAL_TRACE_LIMIT 48
typedef struct {
    double before, after, low, high, duration, nextSample;
    int valid, missing, points;
    struct { double seconds, celsius; } trace[THERMAL_TRACE_LIMIT];
} ThermalLog;

static bool usable_temperature(double value) { return isfinite(value) && value >= 5 && value <= 125; }

static void thermal_accumulate(ThermalLog *log, double value) {
    if (!usable_temperature(value)) { log->missing++; return; }
    if (log->valid++ == 0) log->low = log->high = value;
    log->low = fmin(value, log->low);
    log->high = fmax(value, log->high);
}
static void thermal_sample(ThermalLog *log, double time, double value) {
    thermal_accumulate(log, value);
    if (usable_temperature(value) && log->points < THERMAL_TRACE_LIMIT) {
        log->trace[log->points].seconds = time;
        log->trace[log->points].celsius = value;
        log->points++;
    }
}

static void thermal_number(FILE *stream, double value) {
    if (usable_temperature(value)) fprintf(stream, "%.2f", value); else fputs("null", stream);
}

static void thermal_emit(FILE *stream, const ThermalLog *log) {
    fprintf(stream, "[XTools:thermal]{\"start\":"); thermal_number(stream, log->before);
    fputs(",\"end\":", stream); thermal_number(stream, log->after);
    fputs(",\"minimum\":", stream); thermal_number(stream, log->low);
    fputs(",\"maximum\":", stream); thermal_number(stream, log->high);
    fprintf(stream, ",\"seconds\":%.2f,\"samples\":%d,\"missing\":%d,\"trace\":[",
            log->duration, log->valid, log->missing);
    for (int i=0; i<log->points; i++)
        fprintf(stream, "%s{\"seconds\":%.2f,\"celsius\":%.2f}", i ? "," : "", log->trace[i].seconds, log->trace[i].celsius);
    fputs("]}[/XTools:thermal]\n", stream);
}
