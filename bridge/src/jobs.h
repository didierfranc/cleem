// Web page requests run by the Bluetooth task: Expert Mode reads, schedules, clock setting.
// The payload is built on the stick (lib/airzone/expert.h) from validated values; the page never
// supplies JSON. Recent responses remain viewable
// (Expert Mode › Responses).
#pragma once

#include <Arduino.h>

#include <string>
#include <vector>

struct Job {
    enum State : uint8_t { queued, running, done, failed };
    uint32_t id = 0;
    std::string label;      // "info", "mod_ws_sched #2"…
    std::string payload;
    std::string expect;     // key expected in the response (e.g. "sched" in quotes), empty otherwise
    uint32_t timeoutMs = 20000;
    bool write = false;
    State state = queued;
    std::string error;
    std::string response;   // truncated beyond kMaxResponse
    uint32_t bytes = 0;     // size of the received response
    uint32_t at = 0;        // millis() at completion
    int64_t epochMs = 0;    // set_local_time: time sent
};

/// Queues a job; 0 if the queue is full (one controller, one thing at a time).
uint32_t submitJob(const std::string& label, const std::string& payload, uint32_t timeoutMs, bool write,
                   const std::string& expect = "", int64_t epochMs = 0);
/// Copy of a job (without the response if `withResponse` is false). false if unknown.
bool findJob(uint32_t id, Job& out, bool withResponse = true);
/// Finished jobs, newest first, without their response.
std::vector<Job> recentJobs();
/// Number of queued or running jobs.
int pendingJobs();

// Bluetooth task
bool takeJob(Job& out);   // first queued job, marked "running"
void finishJob(uint32_t id, bool ok, const std::string& response, const std::string& error);
void failQueuedJobs(const char* error);
/// Response read outside the queue (info and topology on connection), for the Responses tab.
void recordResponse(const std::string& label, const std::string& response);

/// Latest info and get_topology_info responses (read on each connection), kept separately:
/// the page derives "Controller info" and the device list from them.
void setDocument(const std::string& label, const std::string& text);
std::string document(const std::string& label);
