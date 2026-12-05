// Protocol and HomeKit mapping tests, on the Mac: `pio test -e native`.
// Same expectations as app/Tests/AirzoneKitTests (byte for byte).
#include <unity.h>

#include <string>

#include "airzone.h"
#include "expert.h"
#include "fixtures.h"
#include "homekit_map.h"

using namespace airzone;

void setUp() {}
void tearDown() {}

static void eq(const std::string& expected, const std::string& actual) {
    TEST_ASSERT_EQUAL_STRING(expected.c_str(), actual.c_str());
}

// Real zone response (two packets concatenated), zona_modos null outside the master zone.
static const char* kZone3 =
    "{\"info\":{\"systemid\":1,\"zoneid\":3,\"params\":{\"zona_modooper_modo\":5,"
    "\"sys_tempminconsigna_tempminconsigna\":\"18.0\",\"sys_tempmaxconsigna_tempmaxconsigna\":\"30.0\","
    "\"zona_modos\":null,\"zona_real_setpoint\":\"19.0\",\"zona_modooper_on\":1,"
    "\"zona_tempconsigna_tempconsigna\":\"19.0\",\"zona_templocal_templocal\":\"18.4\","
    "\"zona_batcob_bateria\":77,\"zona_batcob_cobertura\":84}}}";

static ZoneState zone(bool on, double setpoint, double ambient) {
    ZoneState s;
    s.valid = true;
    s.on = on;
    s.setpoint = setpoint;
    s.ambient = ambient;
    s.hasAmbient = true;
    s.min = 18;
    s.max = 30;
    s.hasBounds = true;
    return s;
}

void test_multipart() {
    auto f = multipart("{\"cmd\":\"info\"}");
    TEST_ASSERT_EQUAL(1, f.size());
    eq("{\"rx\":1,\"s\":0,\"f\":1,\"d\":\"eyJjbWQiOiJpbmZvIn0=\"}", f[0]);
    auto parts = multipart(std::string(600, 'a'));
    TEST_ASSERT_EQUAL(2, parts.size());
    TEST_ASSERT_TRUE(parts[0].find("\"s\":0,\"f\":0") != std::string::npos);
    TEST_ASSERT_TRUE(parts[1].find("\"s\":1,\"f\":1") != std::string::npos);
    TEST_ASSERT_EQUAL(1, frames("x", 2).size());
    eq("x", frames("x", 2)[0]);
    eq("YQ==", base64("a"));
    eq("YWI=", base64("ab"));
    eq("YWJj", base64("abc"));
}

void test_requests() {
    eq("{\"cmd\":\"info\"}", infoRequest());
    eq("{\"cmd\": \"get_topology_info\"}", topologyRequest());
    eq("{\"set\": { \"systemid\":1, \"zoneid\":1, \"device_type\":\"az_zone\", \"params\": "
       "{\"zona_tempconsigna_tempconsigna\":\"18\"}} }",
       setpointWrite(1, 1, 18));
    eq("21.5", setpointText(21.5));
    eq("{\"set\": { \"systemid\":1, \"zoneid\":3, \"device_type\":\"az_zone\", \"params\": {\"zona_modooper_on\":0}} }",
       powerWrite(1, 3, false));
    eq("{\"set\": { \"systemid\":1, \"zoneid\":4, \"device_type\":\"az_zone\", \"params\": {\"zona_modooper_modo\":3}} }",
       modeWrite(1, 4, 3));
    const std::string get = zoneStateRequest(1, 2);
    TEST_ASSERT_TRUE(get.rfind("{\"get\": {\"systemid\": 1, \"zoneid\": 2, \"device_type\": \"az_zone\", \"params\": [", 0) == 0);
    TEST_ASSERT_TRUE(get.find("\"zona_modos\"]} }") != std::string::npos);
}

void test_setpoint_bounds() {
    TEST_ASSERT_TRUE(validSetpoint(18, 18, 30));
    TEST_ASSERT_TRUE(validSetpoint(21.5, 18, 30));
    TEST_ASSERT_FALSE(validSetpoint(31, 18, 30));
    TEST_ASSERT_FALSE(validSetpoint(17, 18, 30));
    TEST_ASSERT_FALSE(validSetpoint(18.3, 18, 30));
}

void test_completeness() {
    TEST_ASSERT_EQUAL(int(Completeness::incomplete), int(completeness("{\"zones\":[{\"t\":")));
    TEST_ASSERT_EQUAL(int(Completeness::complete), int(completeness("{\"zones\":[{\"t\":17.8,\"n\":\"a}b\"}]}")));
    // Control bytes in a name: stripped before parsing.
    TEST_ASSERT_EQUAL(int(Completeness::complete), int(completeness("{\"name\":\"Night off\x01\x02\x03\"}")));
    TEST_ASSERT_EQUAL(int(Completeness::invalid), int(completeness("[1]")));
    TEST_ASSERT_EQUAL(int(Completeness::incomplete), int(completeness("")));
}

void test_parse() {
    TEST_ASSERT_EQUAL(4, bleVersion("{\"general\":{\"wsver\":\"3.61\",\"ble_version\":4}}"));
    TEST_ASSERT_EQUAL(0, bleVersion("{}"));

    auto zones = parseTopology(
        "{\"devices\":[{\"device_type\":\"az_outputs\",\"systemid\":1},"
        "{\"device_type\":\"az_zone\",\"systemid\":1,\"zoneid\":2,\"name\":\"ZONA 02\"},"
        "{\"device_type\":\"az_zone\",\"systemid\":\"1\",\"zoneid\":\"1\",\"name\":\"ZONA 01\"}]}");
    TEST_ASSERT_EQUAL(2, zones.size());
    TEST_ASSERT_EQUAL(1, zones[0].zoneID);
    eq("ZONA 01", zones[0].name);
    eq("Zona 01", displayName(zones[0].name, 1));
    eq("Zone 3", displayName("", 3));

    auto s = parseZoneState(kZone3);
    TEST_ASSERT_TRUE(s.valid);
    TEST_ASSERT_TRUE(s.on);
    TEST_ASSERT_EQUAL_DOUBLE(19.0, s.setpoint);
    TEST_ASSERT_EQUAL_DOUBLE(18.4, s.ambient);
    TEST_ASSERT_TRUE(s.hasBounds);
    TEST_ASSERT_EQUAL_DOUBLE(18.0, s.min);
    TEST_ASSERT_EQUAL(5, s.mode);
    TEST_ASSERT_EQUAL(0, s.modes.size());
    TEST_ASSERT_EQUAL(77, s.battery);

    auto master = parseZoneState(
        "{\"info\":{\"params\":{\"zona_tempconsigna_tempconsigna\":\"19.0\",\"zona_templocal_templocal\":\"19.5\","
        "\"zona_modos\":[0,3,5,6,9],\"zona_modooper_on\":1}}}");
    TEST_ASSERT_EQUAL(5, master.modes.size());
    TEST_ASSERT_FALSE(parseZoneState("{\"info\":{\"params\":{}}}").valid);
    // Silent thermostat: null temperature, the zone stays readable.
    auto mute = parseZoneState(
        "{\"info\":{\"params\":{\"zona_tempconsigna_tempconsigna\":\"19.0\",\"zona_templocal_templocal\":null}}}");
    TEST_ASSERT_TRUE(mute.valid);
    TEST_ASSERT_FALSE(mute.hasAmbient);
    TEST_ASSERT_EQUAL(hk::off, hk::currentState(mute, Mode::heat));
    TEST_ASSERT_EQUAL(hk::off, hk::clampTarget(hk::cool, {hk::off, hk::heat}));
    Zone a{1, 1, ""}, b{2, 1, ""};
    TEST_ASSERT_NOT_EQUAL(a.key(), b.key());
}

void test_homekit_states() {
    TEST_ASSERT_EQUAL(hk::off, hk::targetState(zone(false, 19, 18), Mode::heat));
    TEST_ASSERT_EQUAL(hk::heat, hk::targetState(zone(true, 19, 18), Mode::heat));
    TEST_ASSERT_EQUAL(hk::cool, hk::targetState(zone(true, 19, 18), Mode::fan));
    TEST_ASSERT_EQUAL(hk::heat, hk::currentState(zone(true, 19, 18), Mode::heat));
    TEST_ASSERT_EQUAL(hk::off, hk::currentState(zone(true, 19, 19.5), Mode::heat));
    TEST_ASSERT_EQUAL(hk::cool, hk::currentState(zone(true, 22, 25), Mode::cool));
    TEST_ASSERT_EQUAL(3, hk::validTargets({}).size());
    TEST_ASSERT_EQUAL(2, hk::validTargets({0, 3, 5, 6}).size());   // no cooling
    // Setpoint below the bound: shown at the bound.
    TEST_ASSERT_EQUAL_DOUBLE(18.0, hk::displayedSetpoint(zone(false, 17, 17)));
}

void test_homekit_plan() {
    const std::vector<int> modes{0, 3, 5, 6, 9};
    auto p = hk::planTarget(hk::off, zone(true, 19, 18), Mode::heat, modes);
    TEST_ASSERT_TRUE(p.ok && p.setPower && !p.powerOn && !p.setMode);

    p = hk::planTarget(hk::heat, zone(false, 19, 18), Mode::heat, modes);   // power on only
    TEST_ASSERT_TRUE(p.ok && p.setPower && p.powerOn && !p.setMode);

    p = hk::planTarget(hk::cool, zone(true, 19, 18), Mode::heat, modes);    // change the installation mode
    TEST_ASSERT_TRUE(p.ok && p.setMode && p.mode == Mode::cool && !p.setPower);

    p = hk::planTarget(hk::cool, zone(true, 19, 18), Mode::fan, modes);     // fan → cool
    TEST_ASSERT_TRUE(p.ok && p.setMode && p.mode == Mode::cool);

    p = hk::planTarget(hk::cool, zone(false, 19, 18), Mode::cool, modes);   // already cooling: power on
    TEST_ASSERT_TRUE(p.ok && !p.setMode && p.setPower && p.powerOn);

    p = hk::planTarget(hk::cool, zone(true, 19, 18), Mode::heat, {0, 3, 5}); // cooling unavailable
    TEST_ASSERT_FALSE(p.ok);
}

static uint32_t sequence() {
    static const uint32_t values[] = {1, 1, 1, 1, 1, 1, 1, 1, 5, 1, 8, 0, 8, 5, 8, 2};
    static int i = 0;
    return values[i++ % 16];
}

void test_pairing() {
    TEST_ASSERT_FALSE(hk::allowedSetupCode("11111111"));
    TEST_ASSERT_FALSE(hk::allowedSetupCode("12345678"));
    TEST_ASSERT_FALSE(hk::allowedSetupCode("1234567"));
    TEST_ASSERT_TRUE(hk::allowedSetupCode("51808582"));
    eq("51808582", hk::makeSetupCode(sequence));   // 11111111 rejected, then the next one
    eq("518-08-582", hk::formatSetupCode("51808582"));
    eq("X-HM://0024BRZUUCLEM", hk::setupPayload(51808582, "CLEM", 2));
}

// --- Replay of real responses ----------------------------------------------------------------

using Step = Collector::Step;

static Step feed(Collector& c, const std::string& s) {
    return c.feed(reinterpret_cast<const uint8_t*>(s.data()), s.size());
}

/// Simulates the controller: echo of the write, empty read, then the packets, each after a {"next": {} }.
static std::string replay(const std::string& request, int version, const std::vector<std::string>& packets) {
    const auto written = frames(request, version);
    Collector c(written.back(), version);
    TEST_ASSERT_EQUAL(int(Step::wait), int(feed(c, written.back())));   // echo
    TEST_ASSERT_EQUAL(int(Step::wait), int(feed(c, "")));
    for (size_t i = 0; i < packets.size(); ++i) {
        const Step step = feed(c, packets[i]);
        if (i + 1 == packets.size()) {
            TEST_ASSERT_EQUAL(int(Step::done), int(step));
            break;
        }
        TEST_ASSERT_EQUAL(int(Step::next), int(step));
        TEST_ASSERT_EQUAL(int(Step::wait), int(feed(c, kNext)));        // echo of next
        TEST_ASSERT_EQUAL(int(Step::wait), int(feed(c, packets[i])));   // re-read packet
    }
    TEST_ASSERT_EQUAL(int(packets.size()), c.packets());
    return c.response();
}

void test_replay_info() {
    // info is sent raw (ble_version still unknown) and fits in one packet.
    TEST_ASSERT_EQUAL(4, bleVersion(replay(infoRequest(), 0, kInfoPackets)));
}

void test_replay_topology() {
    auto zones = parseTopology(replay(topologyRequest(), 4, kTopologyPackets));
    TEST_ASSERT_EQUAL(4, zones.size());
    TEST_ASSERT_EQUAL(4, zones[3].zoneID);
    eq("Zona 04", displayName(zones[3].name, 4));
}

void test_replay_zones() {
    auto z1 = parseZoneState(replay(zoneStateRequest(1, 1), 4, kZone1Packets));
    TEST_ASSERT_TRUE(z1.valid);
    TEST_ASSERT_FALSE(z1.on);
    TEST_ASSERT_EQUAL_DOUBLE(17.0, z1.setpoint);   // below the bound of 18: shown as 18 in Home
    TEST_ASSERT_EQUAL_DOUBLE(18.0, hk::displayedSetpoint(z1));
    TEST_ASSERT_EQUAL(0, z1.modes.size());

    auto z4 = parseZoneState(replay(zoneStateRequest(1, 4), 4, kZone4Packets));
    TEST_ASSERT_EQUAL(5, z4.modes.size());         // master zone: zona_modos
    TEST_ASSERT_EQUAL(int(Mode::heat), z4.mode);
    TEST_ASSERT_EQUAL(3, hk::validTargets(z4.modes).size());
}

void test_collector_edges() {
    const uint8_t null = 0;
    Collector c("x", 4);
    TEST_ASSERT_EQUAL(int(Step::notSupported), int(c.feed(&null, 1)));
    // Control bytes in a schedule name: the response is still complete.
    Collector d("x", 4);
    TEST_ASSERT_EQUAL(int(Step::done), int(feed(d, "{\"sched\":[{\"name\":\"Night off\x01\x02\x03\"}]}")));
    // ble_version 0: no pagination, an incomplete JSON is discarded.
    Collector e("x", 0);
    TEST_ASSERT_EQUAL(int(Step::wait), int(feed(e, "{\"a\":")));
    TEST_ASSERT_EQUAL(int(Step::done), int(feed(e, "{\"a\":1}")));
}

// References produced by AirzoneKit (JSONSerialization, .sortedKeys).
void test_schedule_write() {
    using namespace airzone;
    Schedule a;
    a.number = 0; a.name = "Test"; a.enabled = false; a.zones = {{1, 4}}; a.days = {5};
    a.hour = 3; a.minutes = 0; a.power = false; a.hasSetpoint = true; a.setpoint = 19.5;
    TEST_ASSERT_EQUAL_STRING(
        "{\"mod_ws_sched\":{\"sched\":{\"conf\":{\"days\":[5],\"exec\":{\"zona_modooper_on\":0,\"zona_tempconsigna_tempconsigna\":\"19.5\"},\"hour\":3,\"minutes\":0},\"name\":\"Test\",\"prog_enabled\":false,\"schedule_number\":0,\"type\":\"week\",\"zones\":[{\"systemid\":1,\"zone_numbers\":[4]}]}}}",
        scheduleWrite(a).c_str());
    Schedule b;
    b.number = 2; b.name = "Evening/Night 1"; b.enabled = true; b.zones = {{2, 3}, {1, 2}, {1, 1}}; b.days = {6, 0, 6};
    b.hour = 19; b.minutes = 30; b.power = true; b.hasSetpoint = true; b.setpoint = 20; b.mode = cool;
    TEST_ASSERT_EQUAL_STRING(
        "{\"mod_ws_sched\":{\"sched\":{\"conf\":{\"days\":[0,6],\"exec\":{\"zona_modooper_modo\":9,\"zona_modooper_on\":1,\"zona_tempconsigna_tempconsigna\":\"20\"},\"hour\":19,\"minutes\":30},\"name\":\"Evening\\/Night 1\",\"prog_enabled\":true,\"schedule_number\":2,\"type\":\"week\",\"zones\":[{\"systemid\":1,\"zone_numbers\":[1,2]},{\"systemid\":2,\"zone_numbers\":[3]}]}}}",
        scheduleWrite(b).c_str());
    TEST_ASSERT_EQUAL_STRING("{\"del_ws_sched\":{\"sched\":{\"schedule_number\":3}}}", scheduleDelete(3).c_str());
    TEST_ASSERT_TRUE(scheduleDelete(24).empty());
    TEST_ASSERT_TRUE(scheduleDelete(-1).empty());

    std::string error;
    Schedule bad = a; bad.number = 24;
    TEST_ASSERT_FALSE(validSchedule(bad, &error)); TEST_ASSERT_EQUAL_STRING("schedule_number", error.c_str());
    bad = a; bad.days = {7};
    TEST_ASSERT_FALSE(validSchedule(bad, &error)); TEST_ASSERT_EQUAL_STRING("days", error.c_str());
    bad = a; bad.days = {};
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.zones = {};
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.zones = {{1, 4}, {1, 4}};
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.minutes = 60;
    TEST_ASSERT_FALSE(validSchedule(bad));
    for (const char* name : {"", "a\"b", "a\\b", "line\nbreak", "\xc3\xa9t\xc3\xa9", "0123456789012345678901234"}) {
        bad = a; bad.name = name;
        TEST_ASSERT_FALSE_MESSAGE(validSchedule(bad, &error), name);
        TEST_ASSERT_TRUE(scheduleWrite(bad).empty());
    }
    bad = a; bad.setpoint = 9.5;
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.setpoint = 20.3;
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.mode = 0;   // stop: not an offered mode
    TEST_ASSERT_FALSE(validSchedule(bad));
    bad = a; bad.mode = emergencyHeat;
    TEST_ASSERT_FALSE(validSchedule(bad));
}

// References: AirzoneKit's localTimePayload* tests.
void test_local_time() {
    using namespace airzone;
    TEST_ASSERT_EQUAL_STRING(
        "{\"set_local_time\":{\"utc_time\":\"2026-12-06T00:51:00.500Z\",\"utc_offset\":60,\"local_time\":\"2026-12-06T01:51:00.500+01:00\"}}",
        localTimeWrite(1796518260500LL, 60).c_str());
    TEST_ASSERT_EQUAL_STRING("2026-07-02T09:46:40.000-04:00", isoTime(1783000000000LL, -240).c_str());
    TEST_ASSERT_EQUAL_STRING("2026-07-02T13:46:40.000Z", isoTime(1783000000000LL, 0).c_str());
    TEST_ASSERT_EQUAL_STRING("2024-02-29T23:59:59.999+05:30", isoTime(1709231399999LL, 330).c_str());
    TEST_ASSERT_EQUAL_STRING("2026-01-01T00:30:00.000+00:30", isoTime(1767225600000LL, 30).c_str());
    TEST_ASSERT_TRUE(localTimeWrite(0, 60).empty());
    TEST_ASSERT_TRUE(localTimeWrite(1796518260500LL, 900).empty());
    TEST_ASSERT_TRUE(localTimeWrite(1796518260500LL, -721).empty());
}

void test_expert_reads() {
    using namespace airzone;
    TEST_ASSERT_EQUAL_STRING("{\"cmd\":\"get_extrainfo\"}", readRequest("get_extrainfo").c_str());
    TEST_ASSERT_EQUAL_STRING("{\"info_ws_sched\": {}}", readRequest("info_ws_sched").c_str());
    TEST_ASSERT_EQUAL_STRING("{\"cmd\": \"get_topology_info\"}", readRequest("get_topology_info").c_str());
    TEST_ASSERT_TRUE(readRequest("reset").empty());
    TEST_ASSERT_TRUE(readRequest("detect_system").empty());
    TEST_ASSERT_EQUAL_UINT32(100000, readTimeoutMs("get_topology_info"));
    TEST_ASSERT_EQUAL_STRING(
        "{\"getparams\": { \"systemid\":1, \"device_type\":\"az_zone\", \"zoneid\":4, \"type\": \"advanced\"} }",
        paramListRequest(1, 4, "az_zone", "advanced").c_str());
    TEST_ASSERT_TRUE(paramListRequest(1, 4, "az_zone", "all").empty());
    TEST_ASSERT_EQUAL_STRING(
        "{\"get\": {\"systemid\": 1, \"zoneid\": 0, \"device_type\": \"az_system\", \"params\": [\"sys_modos\",\"sys_workingtemp\"]} }",
        paramValuesRequest(1, 0, "az_sys\"tem", {"sys_modos", "sys_working\",temp"}).c_str());
    TEST_ASSERT_TRUE(paramValuesRequest(1, 1, "az_zone", {}).empty());
    TEST_ASSERT_TRUE(paramValuesRequest(1, 1, "az_zone", std::vector<std::string>(11, "a")).empty());
    TEST_ASSERT_TRUE(paramValuesRequest(1, 1, "az_zone", {"ok", "--"}).empty());
}

int main() {
    UNITY_BEGIN();
    RUN_TEST(test_multipart);
    RUN_TEST(test_requests);
    RUN_TEST(test_setpoint_bounds);
    RUN_TEST(test_completeness);
    RUN_TEST(test_parse);
    RUN_TEST(test_homekit_states);
    RUN_TEST(test_homekit_plan);
    RUN_TEST(test_pairing);
    RUN_TEST(test_replay_info);
    RUN_TEST(test_replay_topology);
    RUN_TEST(test_replay_zones);
    RUN_TEST(test_collector_edges);
    RUN_TEST(test_schedule_write);
    RUN_TEST(test_local_time);
    RUN_TEST(test_expert_reads);
    return UNITY_END();
}
