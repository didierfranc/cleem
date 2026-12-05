// Protocol log, like Expert Mode › Log in Cleem: sent frames, received packets,
// info and errors. Nothing is kept on the stick: each line goes to the serial port
// and, if a page is listening, to the /api/log/stream feed (web.cpp). The history lives in the page.
#pragma once

#include <Arduino.h>

#include <string>

enum class LogKind : char { tx = 't', rx = 'r', info = 'i', error = 'e' };

void journal(LogKind kind, const char* format, ...) __attribute__((format(printf, 2, 3)));
/// Raw text (frames, packets), truncated if too long.
void journalText(LogKind kind, const std::string& text);

/// The web server says whether pages are listening: without them, nothing is prepared.
void journalListen(bool on);
/// Events ready to send since the last call (text/event-stream format), then cleared.
std::string journalTake();
