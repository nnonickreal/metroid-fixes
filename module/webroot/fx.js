// Shared bits of the Metroid Fixes launcher, AAC Patcher and Display pages (texts per language).
"use strict";
const FX_MOD = "/data/adb/modules/metroid-fixes";
const FX = {
  ru: {
    sub: "Исправления и улучшения для Nothing Phone (3).",
    haptics: ["Pixel Haptics", "Вибрация как на Pixel"],
    aac: ["AAC Patcher", "Патч AAC 165 → 224 кбит/с"],
    on: "включён", off: "выключен", back: "‹ Назад", checking: "проверяю…",
    hapticsOk: "движок Pixel активен", hapticsNo: "движок Pixel не загружен",
    aacSub: "Поднимает лимит AAC с 165 до 224 кбит/с. <br> Выключение сразу возвращает стоковый Bluetooth.",
    pills: ["стек Bluetooth", "аудио HAL"],
    toggle: "AAC 224 кбит/с", rate: r => r > 0 ? `последний поток: ${Math.round(r / 1000)} кбит/с` : "поток ещё не запускался",
    applying: "применяю, Bluetooth перезапустится (~20 с)…", done: "готово", fail: "не удалось — см. лог",
    note: "Наушники должны подключаться по AAC и заявлять VBR — иначе Nothing OS прячет AAC.",
    display: ["Дисплей", "Баланс белого и чёрный уровень, коррекция зелени на низкой яркости"],
    dspSub: "Попытка фикса желтизны дисплея в тёмных сценах (пока WIP, не особо исправляет проблему)",
    dspPills: ["коррекция", "система держит матрицу"],
    dspToggle: "Калибровка", dspLive: (bl, f) => `подсветка ${bl} · поправка низкой яркости ${Math.round(f * 100)}%`,
    dspPresets: "Пресеты", dspAll: "Везде", dspLow: "Низкая яркость (добавка)",
    dspLowHint: "Действует полностью на минимальной яркости и плавно сходит на нет к порогу. Настраивайте при низкой яркости с тестовой картинкой «почти чёрный».",
    dspGain: ["Красный", "Зелёный", "Синий"], dspOff: ["Чёрный R", "Чёрный G", "Чёрный B"],
    dspThr: "Порог", dspThrNow: "Порог = текущая яркость", dspReset: "Сбросить настройки",
    dspPats: "Тестовые картинки", dspPatHint: "Тап — следующая картинка, на последней — выход.",
    dspPatNames: ["Почти чёрный 0–23", "Почти чёрный по каналам", "Градиенты", "Ступени серого", "Цвета", "Серый 2 %", "Серый 5 %", "Серый 10 %", "Серый 25 %"],
    dspPresetNames: ["Сток", "Анти-зелень", "Анти-зелень+", "Тени светлее"],
    dspNeedOn: "Включите калибровку, чтобы видеть изменения",
    dspCurve: "Тени (кривая гаммы панели)",
    dspCurveHint: "Матрица выше линейная и не может изогнуть тени, поэтому зелень в тёмных оттенках и в видео остаётся. Здесь меняется сама гамма-кривая панели в калибровке QDCM, отдельно по каналам. Значение — множитель канала у чёрного; к уровню «Охват» он плавно возвращается к 1. <br> Применение перезапускает интерфейс.",
    dspCurveCh: ["Красный", "Зелёный", "Синий"], dspCurveW: "Охват",
    dspCurveApply: "Применить (перезапуск UI)", dspCurveArm: "Нажмите ещё раз — UI перезапустится",
    dspCurveOff: "Убрать кривую", dspCurveOn: a => `применена: R ${a.aCR} · G ${a.aCG} · B ${a.aCB} · охват ${a.aCW}`,
    dspCurveStock: "сток", dspCurvePre: ["G −10 %", "G −20 %", "G −30 %, R/B +5 %"],
    dspNote: "Пока включено, адаптивный баланс белого отключён. Выключение возвращает его. <br> Ночной режим, инверсия, коррекция цвета и «дополнительное затемнение» имеют приоритет: пока они включены, коррекция на паузе. <br> Подъём чёрного задаётся в 8-битных кодах у чёрного. Минус убирает свечение канала у самого чёрного.",
  },
  en: {
    sub: "Fixes and improvements for Nothing Phone (3).",
    haptics: ["Pixel Haptics", "Pixel-like haptics"],
    aac: ["AAC Patcher", "AAC patch 165 → 224 kbps"],
    on: "on", off: "off", back: "‹ Back", checking: "checking…",
    hapticsOk: "Pixel engine active", hapticsNo: "Pixel engine not loaded",
    aacSub: "Raises the AAC cap from 165 to 224 kbps. <br> Turning it off brings stock Bluetooth back right away.",
    pills: ["Bluetooth stack", "audio HAL"],
    toggle: "AAC 224 kbps", rate: r => r > 0 ? `last stream: ${Math.round(r / 1000)} kbps` : "no stream yet",
    applying: "applying, Bluetooth restarts (~20 s)…", done: "done", fail: "failed — see log",
    note: "Headphones must connect over AAC and advertise VBR, otherwise Nothing OS hides AAC.",
    display: ["Display", "White balance and black level, low-brightness green fix"],
    dspSub: "An attempt to fix the display\'s yellow tint in dark scenes (WIP, doesn\'t really fix the problem yet)",
    dspPills: ["correction", "system owns the matrix"],
    dspToggle: "Calibration", dspLive: (bl, f) => `backlight ${bl} · low-brightness correction ${Math.round(f * 100)}%`,
    dspPresets: "Presets", dspAll: "Everywhere", dspLow: "Low brightness (extra)",
    dspLowHint: "Fully applied at minimum brightness, fades out towards the threshold. Tune it at low brightness with the “Near black” test pattern.",
    dspGain: ["Red", "Green", "Blue"], dspOff: ["Black R", "Black G", "Black B"],
    dspThr: "Threshold", dspThrNow: "Threshold = current brightness", dspReset: "Reset settings",
    dspPats: "Test patterns", dspPatHint: "Tap for the next pattern; the last one closes.",
    dspPatNames: ["Near black 0–23", "Near black per channel", "Gradients", "Grey steps", "Colours", "Grey 2 %", "Grey 5 %", "Grey 10 %", "Grey 25 %"],
    dspPresetNames: ["Stock", "Anti-green", "Anti-green+", "Lift shadows"],
    dspNeedOn: "Turn calibration on to see changes",
    dspCurve: "Shadows (panel gamma curve)",
    dspCurveHint: "The matrix above is linear and cannot bend the shadows, so dark tones and video stay green. This changes the panel's own gamma curve in the QDCM calibration, per channel. The value is the channel multiplier at black; it eases back to 1 at the “Range” level. <br> Applying restarts the UI.",
    dspCurveCh: ["Red", "Green", "Blue"], dspCurveW: "Range",
    dspCurveApply: "Apply (restarts UI)", dspCurveArm: "Tap again — the UI will restart",
    dspCurveOff: "Remove curve", dspCurveOn: a => `applied: R ${a.aCR} · G ${a.aCG} · B ${a.aCB} · range ${a.aCW}`,
    dspCurveStock: "stock", dspCurvePre: ["G −10 %", "G −20 %", "G −30 %, R/B +5 %"],
    dspNote: "While on, adaptive white balance is off. Turning this off restores it. <br> Night Light, inversion, colour correction and Extra dim take priority: while any is on, the correction pauses. <br> Black lift is in 8-bit codes at black. Negative values remove a channel's glow right above black.",
  },
};
let lang = "en";
const F = () => FX[lang];
const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const rich = s => esc(s).replace(/\s*&lt;br\s*\/?&gt;\s*/g, '<span class="gap"></span>');
function sh(cmd) {
  return new Promise(resolve => {
    if (typeof ksu === "undefined" || !ksu.exec) { resolve({ errno: -1, stdout: "", stderr: "no ksu" }); return; }
    const cb = "__cb" + Date.now() + Math.floor(Math.random() * 1e6);
    window[cb] = (errno, stdout, stderr) => { delete window[cb]; resolve({ errno, stdout: stdout || "", stderr: stderr || "" }); };
    try { ksu.exec(cmd, "{}", cb); } catch (e) { delete window[cb]; resolve({ errno: -1, stdout: "", stderr: String(e) }); }
  });
}
function toast(t, ms) { const el = document.getElementById("toast"); el.textContent = t; el.classList.add("show");
  clearTimeout(toast._t); toast._t = setTimeout(() => el.classList.remove("show"), ms || 1600); }
function el(tag, cls, html) { const e = document.createElement(tag); if (cls) e.className = cls; if (html !== undefined) e.innerHTML = html; return e; }
function listItem(title, small, onOpen, smallCls) {
  const it = el("div", "item", `<div class="t">${esc(title)}<small class="${smallCls || ""}">${esc(small)}</small></div><span class="chev">›</span>`);
  it.addEventListener("click", onOpen);
  return it;
}
async function loadLang() {
  const r = await sh("settings get global phm_haptics_lang");
  lang = r.stdout.trim() === "ru" ? "ru" : "en";
  document.documentElement.lang = lang;
}
function langSwitch(onChange) {
  const box = document.getElementById("lang");
  box.querySelectorAll("button").forEach(b => {
    b.classList.toggle("on", b.dataset.l === lang);
    b.onclick = () => { lang = b.dataset.l; document.documentElement.lang = lang; sh(`settings put global phm_haptics_lang ${lang}`);
      box.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b)); onChange(); };
  });
}
function fadeIn(node) { node.classList.remove("a-fade"); void node.offsetWidth; node.classList.add("a-fade"); }
