// HW-364A: ESP8266 + onboard 0.96" SSD1306 OLED (128x64, I2C 0x3C).
// This board wires the OLED to SDA=D6/GPIO14 and SCL=D5/GPIO12, not D1/D2.
#include <Wire.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>

Adafruit_SSD1306 oled(128, 64, &Wire, -1);

void setup() {
  Serial.begin(115200);
  Wire.begin(14, 12);
  if (!oled.begin(SSD1306_SWITCHCAPVCC, 0x3C)) {
    Serial.println("SSD1306 not found at 0x3C - check SDA/SCL wiring");
    return;
  }
  oled.clearDisplay();
  oled.setTextSize(1);
  oled.setTextColor(SSD1306_WHITE);
  oled.setCursor(0, 0);
  oled.println("Hello HW-364A");
  oled.display();
}

void loop() {}
