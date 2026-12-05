#include "screen.h"

#define LGFX_USE_V1
#include <LovyanGFX.hpp>

#include "config.h"

namespace {

// T-Dongle-S3 ST7735S 80×160: 26/1 offset and inverted colors (like factory_screen).
class Display : public lgfx::LGFX_Device {
    lgfx::Panel_ST7735S panel_;
    lgfx::Bus_SPI bus_;
    lgfx::Light_PWM light_;

  public:
    Display() {
        auto b = bus_.config();
        b.spi_host = SPI2_HOST;
        b.spi_mode = 0;
        b.freq_write = 27000000;
        b.pin_sclk = PIN_TFT_SCLK;
        b.pin_mosi = PIN_TFT_MOSI;
        b.pin_miso = -1;
        b.pin_dc = PIN_TFT_DC;
        bus_.config(b);
        panel_.setBus(&bus_);

        auto p = panel_.config();
        p.pin_cs = PIN_TFT_CS;
        p.pin_rst = PIN_TFT_RST;
        p.panel_width = 80;
        p.panel_height = 160;
        p.offset_x = 26;
        p.offset_y = 1;
        p.invert = true;
        p.rgb_order = false;
        p.readable = false;
        p.bus_shared = false;
        panel_.config(p);

        auto l = light_.config();
        l.pin_bl = PIN_TFT_BL;
        l.invert = true;   // active low
        l.freq = 12000;
        l.pwm_channel = 7;
        light_.config(l);
        panel_.setLight(&light_);

        setPanel(&panel_);
    }
};

Display tft;
constexpr int kWidth = 160;
constexpr int kMargin = 4;         // right margin
constexpr int kTextX = 84;         // right of the QR code (80 px)
constexpr uint16_t kAccent = 0x3D9F;   // Cleem blue
const lgfx::IFont* const kSmall = &fonts::Font0;   // 6×8, smallest readable

// Cuts the text with "..." until it fits in maxW (font already set).
std::string truncated(std::string text, int maxW) {
    if (tft.textWidth(text.c_str()) <= maxW) return text;
    while (!text.empty() && tft.textWidth((text + "...").c_str()) > maxW) text.pop_back();
    return text + "...";
}

// Draws on one line in the given font, or smaller if it overflows, otherwise truncated.
void fit(const std::string& text, int x, int y, const lgfx::IFont* font) {
    const int maxW = kWidth - kMargin - x;
    tft.setFont(font);
    if (tft.textWidth(text.c_str()) > maxW) tft.setFont(kSmall);
    tft.drawString(truncated(text, maxW).c_str(), x, y);
}

// Small font, wraps at spaces; returns the next y.
int wrap(const std::string& text, int x, int y, int maxLines) {
    const int maxW = kWidth - kMargin - x;
    tft.setFont(kSmall);
    const int lineH = tft.fontHeight() + 2;
    std::string rest = text;
    for (int line = 0; line < maxLines && !rest.empty(); ++line) {
        std::string row;
        size_t pos = 0;
        while (pos <= rest.size()) {
            size_t next = rest.find(' ', pos);
            if (next == std::string::npos) next = rest.size();
            const std::string candidate = rest.substr(0, next);
            if (!row.empty() && tft.textWidth(candidate.c_str()) > maxW) break;
            row = candidate;
            pos = next + 1;
        }
        const bool last = line == maxLines - 1 || pos >= rest.size();
        if (last) row = rest;   // the last line takes the rest, truncated if needed
        tft.drawString(truncated(row, maxW).c_str(), x, y);
        y += lineH;
        rest = pos < rest.size() ? rest.substr(pos) : "";
        if (last) break;
    }
    return y;
}

void header(const std::string& title, int x) {
    tft.setTextColor(kAccent);
    fit(title, x, 4, &fonts::Font2);
    tft.setTextColor(TFT_WHITE);
}

}  // namespace

namespace screen {

void begin() {
    tft.init();
    tft.setRotation(1);   // landscape, USB plug on the left
    tft.setBrightness(160);
    tft.fillScreen(TFT_BLACK);
    message("Cleem", "Bridge " CLEEM_BRIDGE_VERSION, "Starting...");
}

void backlight(bool on) { tft.setBrightness(on ? 160 : 0); }

void qr(const std::string& payload, const char* title, const std::string& line1, const std::string& line2) {
    tft.startWrite();
    tft.fillScreen(TFT_BLACK);
    tft.qrcode(payload.c_str(), 0, 0, 80, 1, true);
    header(title, kTextX);
    fit(line1, kTextX, 26, &fonts::Font2);
    if (!line2.empty()) wrap(line2, kTextX, 46, 4);
    tft.endWrite();
}

void message(const char* title, const std::string& line1, const std::string& line2) {
    tft.startWrite();
    tft.fillScreen(TFT_BLACK);
    header(title, 6);
    fit(line1, 6, 30, &fonts::Font2);
    if (!line2.empty()) wrap(line2, 6, 54, 2);
    tft.endWrite();
}

void zone(const std::string& name, float ambient, float setpoint, bool on, const char* footer) {
    char temp[16], target[24];
    snprintf(temp, sizeof temp, "%.1f", ambient);
    snprintf(target, sizeof target, on ? "> %.1f" : "Off", setpoint);
    tft.startWrite();
    tft.fillScreen(TFT_BLACK);
    header(name, 6);
    tft.setFont(&fonts::Font4);
    tft.drawString(temp, 6, 26);
    const int w = tft.textWidth(temp);
    tft.setFont(&fonts::Font2);
    tft.drawString("C", 6 + w + 4, 28);
    fit(target, 6 + w + 22, 30, &fonts::Font2);
    tft.setTextColor(0x8410);
    fit(footer, 6, 66, kSmall);
    tft.endWrite();
}

}  // namespace screen
