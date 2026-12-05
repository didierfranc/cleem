#include "jobs.h"

#include <deque>
#include <map>
#include <mutex>

#include "shared.h"

namespace {

constexpr size_t kMaxQueued = 4;
constexpr size_t kMaxResponse = 16 * 1024;   // per response
constexpr size_t kMaxKept = 16 * 1024;       // for all kept responses (no PSRAM)
constexpr size_t kMaxFinished = 4;

std::mutex mutex;
std::deque<Job> queue;      // queued or running
std::deque<Job> finished;   // oldest to newest
uint32_t nextId = 1;
std::map<std::string, std::string> documents;

void keep(Job&& job) {
    job.bytes = job.response.size();
    if (job.response.size() > kMaxResponse) job.response.resize(kMaxResponse);
    finished.push_back(std::move(job));
    size_t total = 0;
    for (const auto& j : finished) total += j.response.size();
    while (finished.size() > 1 && (finished.size() > kMaxFinished || total > kMaxKept)) {   // keep the latest
        total -= finished.front().response.size();
        finished.pop_front();
    }
}

}  // namespace

uint32_t submitJob(const std::string& label, const std::string& payload, uint32_t timeoutMs, bool write,
                   const std::string& expect, int64_t epochMs) {
    uint32_t id;
    {
        std::lock_guard<std::mutex> lock(mutex);
        if (queue.size() >= kMaxQueued) return 0;
        Job j;
        j.id = id = nextId++;
        j.label = label;
        j.payload = payload;
        j.expect = expect;
        j.timeoutMs = timeoutMs;
        j.write = write;
        j.epochMs = epochMs;
        queue.push_back(std::move(j));
    }
    sendCommand(Command::job, 0);   // wakes the Bluetooth task
    return id;
}

bool findJob(uint32_t id, Job& out, bool withResponse) {
    std::lock_guard<std::mutex> lock(mutex);
    for (const auto* list : {&queue, &finished})
        for (const auto& j : *list)
            if (j.id == id) {
                out = j;
                if (!withResponse) out.response.clear();
                return true;
            }
    return false;
}

std::vector<Job> recentJobs() {
    std::lock_guard<std::mutex> lock(mutex);
    std::vector<Job> out;
    for (auto it = finished.rbegin(); it != finished.rend(); ++it) {
        Job j;
        j.id = it->id;
        j.label = it->label;
        j.write = it->write;
        j.state = it->state;
        j.error = it->error;
        j.bytes = it->bytes;
        j.at = it->at;
        out.push_back(std::move(j));
    }
    return out;
}

int pendingJobs() {
    std::lock_guard<std::mutex> lock(mutex);
    return int(queue.size());
}

bool takeJob(Job& out) {
    std::lock_guard<std::mutex> lock(mutex);
    for (auto& j : queue)
        if (j.state == Job::queued) {
            j.state = Job::running;
            out = j;
            return true;
        }
    return false;
}

void finishJob(uint32_t id, bool ok, const std::string& response, const std::string& error) {
    std::lock_guard<std::mutex> lock(mutex);
    for (auto it = queue.begin(); it != queue.end(); ++it)
        if (it->id == id) {
            Job j = std::move(*it);
            queue.erase(it);
            j.state = ok ? Job::done : Job::failed;
            j.response = response;
            j.error = error;
            j.at = millis();
            j.payload.clear();
            keep(std::move(j));
            return;
        }
}

void failQueuedJobs(const char* error) {
    std::lock_guard<std::mutex> lock(mutex);
    for (auto it = queue.begin(); it != queue.end();) {
        if (it->state == Job::queued) {
            Job j = std::move(*it);
            it = queue.erase(it);
            j.state = Job::failed;
            j.error = error;
            j.at = millis();
            keep(std::move(j));
        } else {
            ++it;
        }
    }
}

void recordResponse(const std::string& label, const std::string& response) {
    std::lock_guard<std::mutex> lock(mutex);
    Job j;
    j.id = nextId++;
    j.label = label;
    j.state = Job::done;
    j.response = response;
    j.at = millis();
    keep(std::move(j));
}

void setDocument(const std::string& label, const std::string& text) {
    std::lock_guard<std::mutex> lock(mutex);
    documents[label] = text.size() > kMaxResponse ? text.substr(0, kMaxResponse) : text;
}

std::string document(const std::string& label) {
    std::lock_guard<std::mutex> lock(mutex);
    auto it = documents.find(label);
    return it == documents.end() ? std::string() : it->second;
}
