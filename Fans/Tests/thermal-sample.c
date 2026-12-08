#include "../Hardware/smc.h"
#include <stdio.h>

// Read-only snapshots for the manually authorized thermal A/B experiment.
int main(void) {
    io_connect_t c = fan_connect();
    if (!c) return 1;
    Fan fans[FAN_LIMIT];
    DieSensors sensors;
    int count = fan_list(c, fans);
    if (count <= 0 || !fan_find_die_sensors(c, &sensors)) { IOServiceClose(c); return 1; }
    double maximum = fan_hottest_die(c, &sensors);
    if (maximum < 5) { IOServiceClose(c); return 1; }
    printf("{\"max_die_c\":%.2f,\"sensor_count\":%d,\"fans\":[", maximum, sensors.count);
    for (int i=0;i<count;i++)
        printf("%s{\"id\":%d,\"rpm\":%.0f,\"maximum\":%.0f,\"target\":%.0f,\"mode\":%.0f}",
               i?",":"",i,fans[i].rpm,fans[i].max,fans[i].goal,fans[i].mode_value);
    puts("]}");
    IOServiceClose(c);
}
