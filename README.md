# Metroid Fixes for Nothing Phone (3)

[English](#english) · [Русский](#русский)

## English

A KernelSU module with fixes for the Nothing Phone (3), all controlled from one WebUI menu:

* **Pixel Haptics:** makes the phone vibrate like a Pixel.
* **AAC Patcher:** raises the Bluetooth AAC bitrate from 165 to 224 kbps.
* **Display:** white balance, black level and a fix for the green cast at low brightness.

### Pixel Haptics
* **Pixel 7 engine.** A small library loaded into the stock vibrator HAL plays Pixel 7 waveforms straight
  into the motor and adds the composition primitives Android expects. Ringtones and long vibrations stay stock.
* **Extra haptics:** notification shade, Quick Settings tiles, brightness and volume sliders,
  recents scrolling, nav handle hold (Circle to Search), keyboard.
* **Per-action tuning:** pattern, strength and character.
There are presets: two built-in ones and custom ones with import and export.

### AAC Patcher
* Lifts the Qualcomm Bluetooth stack's AAC cap and the offload HAL clamp from 165 to 224 kbps. 224 kbps is the
  most that fits one packet at the phone's MTU of 663.
* The libraries are patched right on the phone. On first enable the module copies the stock `libbluetooth_jni.so`
  and `btaudio_offload_if.so` to `/data/adb/metroid-fixes/aac/`. It then builds patched copies on the phone by
  byte-signature search and bind-mounts them.
* Turning it off unmounts the copies and restarts Bluetooth, so stock is back at once. If the signatures are
  not found (another build), nothing is applied.
* It is on by default after install.

### Display (WIP)

* **Problem.** The BOE panel (`rm692j0`) shifts towards green at low backlight, so dark scenes turn into
  green mush.
* **Fix.** Per-channel gain (white balance) and black lift, plus a separate low-brightness correction: it turns on
  below a backlight threshold and is at full strength at minimum brightness. A small service follows the backlight
  and sends the result as the SurfaceFlinger colour matrix. HWC applies it in hardware (DSPP PCC, in linear light),
  so offsets lift or remove a channel right above black and barely touch the highlights. Works in SDR and HDR.
* **Shadow curve.** In short, the panel calibration is rebuilt: the gamma LUT (GC) gets a per-channel multiplier at
  black that eases back to 1 at a chosen signal level (all SDR modes and HDR). The result is bind-mounted over the
  vendor file, and only if the stock file matches its known hash. If two boots in a row do not complete, the module
  goes back to stock.
* While it is on, adaptive white balance (it writes the same matrix) is off. The original value is restored when
  you turn it off or uninstall the module. Night Light, inversion, colour correction and Extra dim take priority:
  while any of them is on, the correction pauses.
* The WebUI has sliders, presets, a threshold taken from the current brightness, and test patterns: near-black
  steps, per-channel near-black, gradients, grey steps, colours and flat grey fields.

### Requirements
Currently **only** the Nothing Phone (3) on Nothing OS `2609242115` with KernelSU is supported. For the SystemUI,
launcher and system haptics you also need an Xposed framework: LSPosed or [Vector](https://github.com/JingMatrix/Vector).

### Install
1. Install `metroid-fixes-v1.x.x.zip` in KernelSU.
2. Install `PixelHapticsSystemUI.apk` and enable it in LSPosed / Vector. Tick the recommended apps (System UI,
   System Framework, Nothing Launcher), then reboot.
3. Open the module's WebUI in KernelSU.

**You can check it in the WebUI, or also with:**

`su -c "sh /data/adb/modules/metroid-fixes/verify.sh"` (haptics)

`su -c "sh /data/adb/modules/metroid-fixes/aac/aacctl.sh status"` (AAC)

`su -c "sh /data/adb/modules/metroid-fixes/display/displayctl.sh status"` (display)

Logs are in `/data/local/tmp/pixel-haptics.log`, `/data/local/tmp/metroid-aac.log` and `/data/local/tmp/metroid-display.log`.

**Revert**
* Pixel engine only: the WebUI, or `su -c "touch /data/adb/modules/metroid-fixes/disable_shim"` and a reboot.
* AAC only: the WebUI or `aacctl.sh off`.
* Display only: the WebUI (or the Stock preset) and "Remove curve", or
  `displayctl.sh off` and `displayctl.sh curve_off`.
* Everything: uninstall the module in KernelSU and reboot.

### Repository layout
```
build.py         builds the module zip (Metroid Fixes = haptics/ + module/)
module/          launcher WebUI (index.html, fx.js), AAC Patcher (aac/aacctl.sh, aac.html),
                 Display (display/displayctl.sh, display/qdcm.awk, display.html)
                 and its additions to customize/service/uninstall
haptics/         Pixel Haptics: build.py (patterns, RRO overlay), hal/ (HAL shim), module/ (scripts, WebUI,
                 presets), xposed/ (PixelHapticsSystemUI.apk)
```

### Build
You need Python 3 with `cryptography`, the Android NDK (r27), and JDK 17 with `r8.jar`.

```sh
NDK=<ndk>/toolchains/llvm/prebuilt/<host>/bin sh haptics/hal/build_hal.sh
python -I build.py                                                   # -> dist/metroid-fixes-<ver>.zip
JDK=<jdk17>/bin R8=<path>/r8.jar python -I haptics/xposed/build_xposed.py   # -> haptics/dist/PixelHapticsSystemUI.apk
```

The first build creates a signing key, `haptics/signing_key.pem`.

To regenerate `haptics/hal/pcm_data.h`, put the Pixel 7 haptic wavetable `cs40l26.bin` in
`haptics/hal/firmware/` (this needs `numpy` and `scipy`). It is not in the repo, for obvious reasons ¯\\\_(ツ)_/¯.

## Русский

KernelSU-модуль с фиксами для Nothing Phone (3), все управляются из одного меню WebUI:

* **Pixel Haptics:** вибрация как на Pixel.
* **AAC Patcher:** битрейт AAC по Bluetooth вместо 165 поднимается до 224 кбит/с.
* **Дисплей:** баланс белого, уровень чёрного и исправление зелени на низкой яркости.

### Pixel Haptics
* **Движок Pixel 7.** Небольшая библиотека в стоковом вибро-HAL играет формы волны Pixel 7 прямо в мотор
  и добавляет примитивы, которых ждёт Android. Рингтоны и длинные вибрации остаются стоковыми.
* **Дополнительные отклики:** шторка, плитки быстрых настроек, слайдеры яркости и громкости,
  прокрутка недавних, удержание полоски (Circle to Search), клавиатура.
* **Настройка каждого действия:** паттерн, сила и характер. 
Есть пресеты: два встроенных и кастомные с импортом и экспортом.

### AAC Patcher
* Снимает ограничение AAC в Bluetooth-стеке Qualcomm и в offload-HAL: вместо 165 становится 224 кбит/с.
  224 кбит/с — максимум, который помещается в один пакет при MTU телефона 663.
* Библиотеки патчатся прямо на телефоне. При первом включении модуль копирует стоковые `libbluetooth_jni.so`
  и `btaudio_offload_if.so` в `/data/adb/metroid-fixes/aac/`. Потом прямо на телефоне собирает из них
  пропатченные копии поиском по байтовым сигнатурам и подключает их bind-mount.
* При выключении копии отмонтируются, Bluetooth перезапускается, и сразу возвращается сток. Если сигнатуры
  не найдены (другая сборка), ничего не применяется.
* После установки включено по умолчанию.

### Дисплей (WIP)


* **Проблема.** Панель BOE (`rm692j0`) на низкой подсветке уходит в зелень, и тёмные сцены превращаются в
  зелёную кашу.
* **Исправление.** Усиление по каналам (баланс белого) и подъём чёрного. Плюс отдельная поправка для низкой
  яркости: она включается ниже порога подсветки и на минимальной яркости действует полностью. Небольшой
  сервис следит за подсветкой и передаёт результат как матрицу цвета SurfaceFlinger. HWC применяет её
  аппаратно (DSPP PCC, в линейном свете), поэтому смещения поднимают или убирают канал прямо над чёрным
  и почти не трогают светлые тона. Работает в SDR и HDR.
* **Кривая теней.** Вкратце, пересобирается калибровка панели: гамма-LUT (GC) получает множитель по
  каналам у чёрного, который плавно возвращается к 1 к заданному уровню сигнала (все SDR-режимы и HDR).
  Результат подключается bind-mount поверх вендорного файла, и только если стоковый файл совпадает с известным
  хешем. Если две загрузки подряд не завершились, модуль возвращает сток.
* Пока включено, адаптивный баланс белого (он пишет ту же матрицу) выключен. Исходное значение
  возвращается при выключении или удалении модуля. Ночной режим, инверсия, коррекция цвета и «дополнительное
  затемнение» важнее: пока любой из них включён, коррекция на паузе.
* В WebUI есть слайдеры, пресеты, порог по текущей яркости и тестовые картинки: ступени почти чёрного,
  почти чёрный по каналам, градиенты, ступени серого, цвета и однотонные серые поля.

### Требования
На данный момент поддерживается **только** Nothing Phone (3) на Nothing OS `2609242115` с KernelSU. Для вибрации в SystemUI, лаунчере и системе ещё
нужен Xposed: LSPosed или [Vector](https://github.com/JingMatrix/Vector).

### Установка
1. Установите `metroid-fixes-v1.x.x.zip` в KernelSU.
2. Установите `PixelHapticsSystemUI.apk` и включите его в LSPosed / Vector. Отметьте рекомендуемые
   приложения (System UI, System Framework, Nothing Launcher) и перезагрузитесь.
3. Откройте WebUI модуля в KernelSU.

**Проверить можно через WebUI, но ещё:** 

`su -c "sh /data/adb/modules/metroid-fixes/verify.sh"` (вибрация)

`su -c "sh /data/adb/modules/metroid-fixes/aac/aacctl.sh status"` (AAC)

`su -c "sh /data/adb/modules/metroid-fixes/display/displayctl.sh status"` (дисплей)

Логи лежат в `/data/local/tmp/pixel-haptics.log`, `/data/local/tmp/metroid-aac.log` и `/data/local/tmp/metroid-display.log`.

**Откат**
* Только движок Pixel: WebUI или `su -c "touch /data/adb/modules/metroid-fixes/disable_shim"` и перезагрузка.
* Только AAC: WebUI или `aacctl.sh off`.
* Только дисплей: WebUI (или пресет «Сток») и нажать «Убрать кривую», либо
  `displayctl.sh off` и `displayctl.sh curve_off`.
* Полностью: удалить модуль в KernelSU и перезагрузиться.

### Сборка
Нужны Python 3 с `cryptography`, Android NDK (r27) и JDK 17 с `r8.jar`. Команды и
структура репозитория описаны в английском разделе выше, результат появится в `dist/`.

Первая сборка создаёт ключ подписи `haptics/signing_key.pem`.

Чтобы пересобрать `haptics/hal/pcm_data.h`, положите таблицу вибраций Pixel 7 `cs40l26.bin` в
`haptics/hal/firmware/` (нужны `numpy` и `scipy`). В репозитории её нет по понятным причинам ¯\\\_(ツ)_/¯.