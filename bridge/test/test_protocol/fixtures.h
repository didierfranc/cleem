// Real packets read from a CE8 controller (firmware 3.61, ble_version 4), taken from the Cleem log.
// MAC address replaced. Each array is the sequence of useful reads of one response.
#pragma once
#include <vector>
#include <string>

static const std::vector<std::string> kInfoPackets = {"{ \"general\": {\"wsver\":\"3.61\",\"mver\":\"2.4.2.0\",\"mstatus\":0,\"mac\":\"00:00:00:00:00:00\",\"ble_version\":4,\"ws_type\":4}}"};
static const std::vector<std::string> kTopologyPackets = {
    "{\"devices\":[{\"device_type\":\"az_outputs\",\"systemid\":1,\"units\":0},{\"units\":0,\"systemid\":1,\"device_type\":\"az_system\",\"ws_sched_available\":1,\"ws_sched_param_indep\":1,\"ws_sched_calendar_available\":1,\"wizard_available\":1,\"new_",
    "virtual_zones_allowed\":0,\"valves_per_zone_limit\":8},{\"units\":0,\"systemid\":1,\"zoneid\":1,\"device_type\":\"az_zone\",\"name\":\"ZONA 01\"},{\"units\":0,\"systemid\":1,\"zoneid\":2,\"device_type\":\"az_zone\",\"name\":\"ZONA 02\"},{\"units\":0,\"sy",
    "stemid\":1,\"zoneid\":3,\"device_type\":\"az_zone\",\"name\":\"ZONA 03\"},{\"units\":0,\"systemid\":1,\"zoneid\":4,\"device_type\":\"az_zone\",\"name\":\"ZONA 04\"}],\"ws_detect_system_disabled\":1}",
};
static const std::vector<std::string> kZone1Packets = {
    "{\"info\":{\"systemid\":1,\"zoneid\":1,\"params\":{\"zona_modooper_modo\":5,\"sys_tempminconsigna_tempminconsigna\":\"18.0\",\"sys_tempmaxconsigna_tempmaxconsigna\":\"30.0\",\"zona_modos\":null,\"zona_real_setpoint\":\"17.0\",\"zona_modooper_on\"",
    ":0,\"zona_tempconsigna_tempconsigna\":\"17.0\",\"zona_templocal_templocal\":\"17.0\",\"zona_batcob_bateria\":80,\"zona_batcob_cobertura\":80}}}",
};
static const std::vector<std::string> kZone4Packets = {
    "{\"info\":{\"systemid\":1,\"zoneid\":4,\"params\":{\"zona_modooper_modo\":5,\"sys_tempminconsigna_tempminconsigna\":\"18.0\",\"sys_tempmaxconsigna_tempmaxconsigna\":\"30.0\",\"zona_modos\":[0,3,5,6,9],\"zona_real_setpoint\":\"19.0\",\"zona_modoo",
    "per_on\":0,\"zona_tempconsigna_tempconsigna\":\"19.0\",\"zona_templocal_templocal\":\"18.6\",\"zona_batcob_bateria\":85,\"zona_batcob_cobertura\":72}}}",
};
