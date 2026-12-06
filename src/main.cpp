#include <Arduino.h>
#include "RTC.h"
#include <NTPClient.h>
#include <ArduinoHttpClient.h>
#include <ArduinoBLE.h>
#include "ArduinoGraphics.h"
#include "Arduino_LED_Matrix.h"
#include <WiFiS3.h>
#include <WiFiUdp.h>
#include <ArduinoJson.h>
#include "secrets.h"
#include <EEPROM.h>

int wifiStatus = WL_IDLE_STATUS;
int receivedTimeMinutes;
const int EEPROM_ADDRESS_SAVED_TIME = 0;
int savedTimeMinutes = 0;
bool hasSavedTimeMinutes = false;
bool hasReceivedTimeMinutes = false;
unsigned long startMillis = 0;
unsigned long durationMillis = 0;
bool shouldResetDuration = true;
bool shouldResetPrecipitationProbability = true;
bool needUmbrella = false;

WiFiUDP Udp;
NTPClient timeClient(Udp, "pool.ntp.org", 9 * 3600);

BLEService scheduleService("09B10000-E8F2-539E-4F6C-D104768A1222");
BLEUnsignedShortCharacteristic switchCharacteristic("69B10201-E8F2-507E-4F6C-D104762A1214", BLERead | BLEWrite);

ArduinoLEDMatrix matrix;

void blePeripheralConnectHandler(BLEDevice central){
  Serial.print("Connected event, central: ");
  Serial.println(central.address());
}

void blePeripheralDisconnectHandler(BLEDevice central){
  Serial.print("Disconnected event, central: ");
  Serial.println(central.address());
}

void switchCharacteristicWritten(BLEDevice central, BLECharacteristic characteristic){
  (void)central;
  (void)characteristic;

  Serial.println("Characteristic event, written: ");

  const unsigned short receivedData = switchCharacteristic.value();
  const int hour = receivedData / 100;
  const int minute = receivedData % 100;
  if(hour >= 24 || minute >= 60){
    Serial.println("0000~2359の時刻を入力してください");
    return;
  }
  receivedTimeMinutes = hour * 60 + minute;

  EEPROM.put(EEPROM_ADDRESS_SAVED_TIME, receivedTimeMinutes);

  hasReceivedTimeMinutes = true;
  shouldResetDuration = true;
  shouldResetPrecipitationProbability = true;
}

void printWifiStatus(){
  Serial.print("SSID: ");
  Serial.println(WiFi.SSID());

  IPAddress ip = WiFi.localIP();
  Serial.print("IP Address: ");
  Serial.println(ip);

  long rssi = WiFi.RSSI();
  Serial.print("signal strength(RSSI):");
  Serial.print(rssi);
  Serial.println(" dBm");
}

void connectToWiFi(){
  if(WiFi.status() == WL_NO_MODULE){
    Serial.println("Communication with WiFi module failed!");
    while(true);
  }

  String fv = WiFi.firmwareVersion();
  if(fv < WIFI_FIRMWARE_LATEST_VERSION){
    Serial.println("Please upgrade the firmware");
  }

  while (WiFi.status() != WL_CONNECTED){
    Serial.print("Attempting to connect to SSID: ");
    Serial.println( ssid );

    wifiStatus = WiFi.begin(ssid, pass);
    delay(10000);
  }

  Serial.print("Connected to WiFi");
  printWifiStatus();
}

void setupBLE(){
  if(!BLE.begin()){
    Serial.println("starting Bluetooth Low Energy module failed!");

    while(1);
  }

  BLE.setLocalName("morning_guide");
  BLE.setAdvertisedService(scheduleService);

  scheduleService.addCharacteristic(switchCharacteristic);

  BLE.addService(scheduleService);

  BLE.setEventHandler(BLEConnected, blePeripheralConnectHandler);
  BLE.setEventHandler(BLEDisconnected, blePeripheralDisconnectHandler);

  switchCharacteristic.setEventHandler(BLEWritten, switchCharacteristicWritten);

  BLE.advertise();

  Serial.println("Bluetooth device active, waiting for connections...");
  Serial.println("出発時刻を入力してください");
}

void setupRTC(){
  RTC.begin();
  Serial.println("\nStarting connection to server...");
  timeClient.begin();
  int retry = 0;
  bool isUpdated = timeClient.update();
  while(!isUpdated && retry < 3){
    Serial.print("WiFi status");
    Serial.println(WiFi.status());

    Serial.print("signal strength(RSSI):");
    Serial.print(WiFi.RSSI());
    Serial.println(" dBm");

    delay(5000);
    isUpdated = timeClient.forceUpdate();
    retry++;
    Serial.print("NTP retry:");
    Serial.print(retry);
    if(isUpdated){
      Serial.println(" success");
    }else{
      Serial.println(" fail");
    }
  }

  if(isUpdated){
    auto unixTime = timeClient.getEpochTime();
    Serial.print("Unix time = ");
    Serial.println(unixTime);
    RTCTime timeToSet = RTCTime(unixTime);
    RTC.setTime(timeToSet);

    RTCTime currentTime;
    RTC.getTime(currentTime);
    Serial.println("The RTC was just set to: " + String(currentTime));
  }else{
    Serial.println("NTP update failed.");
    return;
  }
}

int getCurrentTimeMinutes(){
  RTCTime currentTime;
  RTC.getTime(currentTime);
  const int currentHour = currentTime.getHour();
  const int currentMinutes = currentTime.getMinutes();
  return currentHour * 60 + currentMinutes;
}

void setDurationMillis(int timeMinutes){
  const int minutesPerDay = 24 * 60;
  const int currentTimeMinutes = getCurrentTimeMinutes();
  int remainingTimeMinutes = timeMinutes - currentTimeMinutes;

  if(remainingTimeMinutes <= 0){
    // 受信時刻が現在時刻以前の時は、受信時刻を明日の日時に変換する
    remainingTimeMinutes += minutesPerDay;
  }

  startMillis = millis();
  durationMillis = remainingTimeMinutes * 60UL * 1000UL;
}

int getRemainingTime(int timeMinutes){
  if(shouldResetDuration){
    setDurationMillis(timeMinutes);
    shouldResetDuration = false;
  }
  unsigned long elapsedMillis = millis() - startMillis;

  if(elapsedMillis >= durationMillis){
    return 0;
  }

  int remainingTimeMinutes = (durationMillis - elapsedMillis) / (60UL * 1000UL);
  return remainingTimeMinutes;
}

void displayRemainingTime(int remainingTimeMinutes){
  matrix.beginDraw();
  matrix.clear();
  matrix.stroke(0xFFFFFFFF);
  if(remainingTimeMinutes >= 100){
    matrix.textFont(Font_4x6);
    matrix.beginText(0, 1, 0xFFFFFF);
    matrix.print("99+");
  }else if(remainingTimeMinutes >= 10){
    matrix.textFont(Font_5x7);
    matrix.beginText(1, 1, 0xFFFFFF);
    matrix.print(remainingTimeMinutes);
  }else if(remainingTimeMinutes >= 1){
    matrix.textFont(Font_5x7);
    matrix.beginText(3, 1, 0xFFFFFF);
    matrix.print(remainingTimeMinutes);
  }else {
    matrix.textFont(Font_5x7);
    matrix.beginText(1, 1, 0xFFFFFF);
    matrix.print("GO");
  }
  matrix.endText();
  matrix.endDraw();
  delay(1000);
}

int getPrecipitationProbability(int dayOffset){
  const char server[] = "api.open-meteo.com";
  const char pagepath[] = "/v1/forecast?latitude=35.6895&longitude=139.6917&daily=precipitation_probability_max&timezone=Asia%2FTokyo&forecast_days=2";
  const int port = 443;

  if(dayOffset != 0 && dayOffset != 1){
    Serial.println("dayOffsetは、0か1を指定してください");
    // 異常値を返す
    return -1;
  }

  WiFiSSLClient wifi;
  HttpClient client = HttpClient(wifi, server, port);
  client.get(pagepath);

  int statusCode = client.responseStatusCode();
  String response = client.responseBody();
  client.stop();

  if(statusCode != 200){
    Serial.print("HTTP request failed. Status Code: ");
    Serial.println(statusCode);
    // 異常値を返す
    return -1;
  }

  JsonDocument doc;
  DeserializationError error = deserializeJson(doc, response);
  if(error){
    Serial.print("JSON parse failed: ");
    Serial.println(error.c_str());
    // 異常値を返す
    return -1;
  }

  if (doc["daily"]["precipitation_probability_max"][dayOffset].is<int>()){
    int precipitation_probability_max = doc["daily"]["precipitation_probability_max"][dayOffset];
    return precipitation_probability_max;
  }else{
    Serial.println("降水確率の取得に失敗しました");
    // 異常値を返す
    return -1;
  }
}

void updateUmbrellaStatus(int timeMinutes){
  if(!shouldResetPrecipitationProbability){
    return;
  }

  int dayOffset;
  const int currentTimeMinutes = getCurrentTimeMinutes();

  // 受信時刻が現在時刻以前の時は、明日の天気を取得する
  if(timeMinutes <= currentTimeMinutes){
    dayOffset = 1;
  }else{
    dayOffset = 0;
  }

  const int precipitation_probability_max = getPrecipitationProbability(dayOffset);
  if(precipitation_probability_max < 0){
    Serial.println("天気予報の取得に失敗しました");
    return;
  }

  if(precipitation_probability_max >= 30){
    needUmbrella = true;
  }else{
    needUmbrella = false;
  }
  shouldResetPrecipitationProbability = false;
}

void displayUmbrellaStatus(){
  matrix.beginDraw();
  matrix.clear();
  matrix.stroke(0xFFFFFFFF);
  uint8_t frame[8][12] = {
  { 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 },
  { 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0 },
  { 0, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0 },
  { 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 0 },
  { 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0 },
  { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0 },
  { 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 1 },
  { 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 }
  };
  matrix.renderBitmap(frame, 8, 12);
  matrix.endDraw();
  delay(1000);
}

void setup(){
  Serial.begin(115200);

  setupBLE();
  connectToWiFi();
  setupRTC();
  matrix.begin();
  EEPROM.get(EEPROM_ADDRESS_SAVED_TIME, savedTimeMinutes);
  if(savedTimeMinutes >= 0 && savedTimeMinutes < 24*60){
    hasSavedTimeMinutes = true;
  }
  Serial.print("保存した時刻は、");
  Serial.println(savedTimeMinutes);
}

void loop(){
  int remainingTimeMinutes;
  // 出発時刻を受信するまでは、ポーリングを行う
  // 受信後は、ポーリングを行わずに、残り時間の計算のみを行う
  if(hasReceivedTimeMinutes){
    remainingTimeMinutes = getRemainingTime(receivedTimeMinutes);
    updateUmbrellaStatus(receivedTimeMinutes);
    displayRemainingTime(remainingTimeMinutes);
    Serial.println(remainingTimeMinutes);
  }else{
    if(hasSavedTimeMinutes){
      remainingTimeMinutes = getRemainingTime(savedTimeMinutes);
      updateUmbrellaStatus(savedTimeMinutes);
      displayRemainingTime(remainingTimeMinutes);
    }
    BLE.poll();
  }
  // if(needUmbrella){
    displayUmbrellaStatus();
  // }
  delay(1000);
}