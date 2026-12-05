#include "journal.h"

#include <ArduinoJson.h>

#include <cstdarg>
#include <mutex>

namespace {

constexpr size_t kMaxText = 400;
// One loop iteration's worth: the main loop sends and clears right away. Beyond that
// (slow page), lines are lost for the page, not for the serial port.
constexpr size_t kMaxPending = 4 * 1024;

std::mutex mutex;
bool listening = false;
std::string pending;
uint32_t nextSeq = 1;
bool dropped = false;

const char* tag(LogKind k) {
    switch (k) {
        case LogKind::tx: return "tx";
        case LogKind::rx: return "rx";
        case LogKind::error: return "error";
        default: return "info";
    }
}

std::string event(uint32_t seq, uint32_t at, char kind, const std::string& text) {
    JsonDocument doc;
    doc["seq"] = seq;
    doc["at"] = at;
    doc["kind"] = String(kind);
    doc["text"] = text;
    std::string line = "data: ";
    serializeJson(doc, line);
    line += "\n\n";
    return line;
}

}  // namespace

void journalText(LogKind kind, const std::string& text) {
    std::string t = text.size() > kMaxText ? text.substr(0, kMaxText) + "…" : text;
    Serial.printf("[%s] %s\n", tag(kind), t.c_str());
    std::lock_guard<std::mutex> lock(mutex);
    const uint32_t seq = nextSeq++;
    if (!listening) return;
    std::string line = event(seq, millis(), char(kind), t);
    if (pending.size() + line.size() > kMaxPending) {
        dropped = true;
        return;
    }
    pending += line;
}

void journal(LogKind kind, const char* format, ...) {
    char buf[256];
    va_list args;
    va_start(args, format);
    vsnprintf(buf, sizeof buf, format, args);
    va_end(args);
    journalText(kind, buf);
}

void journalListen(bool on) {
    std::lock_guard<std::mutex> lock(mutex);
    listening = on;
    if (!on) {
        std::string().swap(pending);
        dropped = false;
    }
}

std::string journalTake() {
    std::lock_guard<std::mutex> lock(mutex);
    std::string out;
    out.swap(pending);
    if (dropped) {
        out += event(nextSeq++, millis(), char(LogKind::info), "some lines were skipped (page too slow)");
        dropped = false;
    }
    return out;
}
