#include "portal.h"

#include <DNSServer.h>
#include <HomeSpan.h>
#include <WebServer.h>
#include <WiFi.h>

#include "config.h"
#include "screen.h"
#include "shared.h"

namespace {

std::string randomPassword() {
    static const char* alphabet = "abcdefghjkmnpqrstuvwxyz23456789";   // no ambiguous characters
    std::string p;
    for (int i = 0; i < 10; ++i) p += alphabet[esp_random() % 31];
    return p;
}

String escape(const String& s) {
    String out;
    for (char c : s) {
        switch (c) {
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            case '&': out += "&amp;"; break;
            case '"': out += "&quot;"; break;
            default: out += c;
        }
    }
    return out;
}

const char* kStyle =
    "<meta name='viewport' content='width=device-width,initial-scale=1'>"
    "<style>body{font-family:-apple-system,sans-serif;margin:24px;max-width:420px}"
    "h1{font-size:22px}select,input,button{font-size:17px;width:100%;padding:10px;margin:6px 0 14px;"
    "box-sizing:border-box;border-radius:10px;border:1px solid #ccc}"
    "button{background:#3b82f6;color:#fff;border:0}p{color:#555}</style>";

}  // namespace

void runSetupPortal() {
    portalActive = true;   // the Bluetooth task pauses: the radio stays on the setup network
    screen::message("Wi-Fi setup", "Scanning Wi-Fi...");
    WiFi.mode(WIFI_AP_STA);
    WiFi.disconnect();
    const int found = WiFi.scanNetworks();
    String options;
    for (int i = 0; i < found; ++i) {
        const String ssid = WiFi.SSID(i);
        if (ssid.isEmpty() || options.indexOf(">" + escape(ssid) + "<") >= 0) continue;
        options += "<option>" + escape(ssid) + "</option>";
    }

    const std::string password = randomPassword();
    WiFi.softAP(SETUP_AP_SSID, password.c_str());
    delay(200);
    const IPAddress ip = WiFi.softAPIP();
    Serial.printf("[setup] access point %s / %s at %s\n", SETUP_AP_SSID, password.c_str(), ip.toString().c_str());

    // The "WIFI:" QR code joins the setup network from the iPhone camera.
    screen::qr("WIFI:T:WPA;S:" SETUP_AP_SSID ";P:" + password + ";;", "Wi-Fi setup", "Scan with", "your iPhone camera");

    DNSServer dns;
    dns.start(53, "*", ip);
    WebServer server(80);
    uint32_t restartAt = 0;

    server.on("/", HTTP_GET, [&]() {
        String page = String("<!doctype html><html><head><title>Cleem Bridge</title>") + kStyle +
                      "</head><body><h1>Cleem Bridge</h1><p>Choose your home Wi-Fi. The bridge will restart, find "
                      "your Airzone controller and show the Apple Home code.</p>"
                      "<form method='post' action='/save'><label>Network</label><select name='ssid'>" +
                      options +
                      "</select><label>Or type its name</label><input name='other' autocapitalize='none'>"
                      "<label>Password</label><input name='pwd' type='password'>"
                      "<button type='submit'>Save</button></form></body></html>";
        server.send(200, "text/html", page);
    });

    server.on("/save", HTTP_POST, [&]() {
        String ssid = server.arg("other");
        ssid.trim();
        if (ssid.isEmpty()) ssid = server.arg("ssid");
        if (ssid.isEmpty()) {
            server.sendHeader("Location", "/");
            server.send(302);
            return;
        }
        homeSpan.setWifiCredentials(ssid.c_str(), server.arg("pwd").c_str());
        server.send(200, "text/html",
                    String("<!doctype html><html><head>") + kStyle +
                        "</head><body><h1>Saved</h1><p>The bridge is restarting and joining " + escape(ssid) +
                        ". Look at its screen for the next step.</p></body></html>");
        screen::message("Wi-Fi saved", "Restarting...");
        restartAt = millis() + 2000;   // let the page show on the iPhone
    });

    // Any other address redirects to the page: the iPhone opens the captive page by itself.
    server.onNotFound([&]() {
        server.sendHeader("Location", String("http://") + ip.toString() + "/");
        server.send(302);
    });
    server.begin();

    for (;;) {
        dns.processNextRequest();
        server.handleClient();
        if (restartAt && int32_t(millis() - restartAt) > 0) ESP.restart();
        delay(2);
    }
}
