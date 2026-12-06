// phmvib: LD_PRELOAD shim for the Nothing Phone (3) vibrator HAL
// (vendor.qti.hardware.vibrator.service).
//
// It interposes AServiceManager_addService() and registers its own IVibrator in place of the stock
// one. That binder:
//   * adds COMPOSE_EFFECTS and implements the composition calls, playing Pixel 7 waveforms straight
//     into the motor through the RichTap char device;
//   * forwards every other transaction to the stock HAL;
//   * wraps the RichTap extension and plays performHe() marker patterns (one transient,
//     Intensity 1, Frequency 70..96) as Pixel PCM instead of Nothing's prebaked effects.
// Every failure path falls back to forwarding.
#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <android/log.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <cmath>
#include <cstdio>
#include <cerrno>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "pcm_data.h"

#define TAG "PHMVIB"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

extern "C" {
// LL-NDK symbols exported by libbinder_ndk but missing from the NDK headers.
binder_status_t AServiceManager_addService(AIBinder* binder, const char* instance);
void AIBinder_markVintfStability(AIBinder* binder) __attribute__((weak));
}

namespace {

constexpr const char* kVibInstance = "android.hardware.vibrator.IVibrator/default";
constexpr const char* kVibDesc = "android.hardware.vibrator.IVibrator";
constexpr const char* kCbDesc = "android.hardware.vibrator.IVibratorCallback";
constexpr const char* kRtDesc = "vendor.aac.hardware.richtap.vibrator.IRichtapVibrator";

enum : transaction_code_t {
    TX_GET_CAPABILITIES = 1, TX_OFF = 2, TX_ON = 3, TX_PERFORM = 4,
    TX_GET_DELAY_MAX = 8, TX_GET_SIZE_MAX = 9, TX_GET_PRIMITIVES = 10,
    TX_GET_PRIMITIVE_DURATION = 11, TX_COMPOSE = 12,
};
constexpr transaction_code_t RT_PERFORM_HE = 12;   // IRichtapVibrator.performHe (oneway)
constexpr transaction_code_t RT_STOP = 4, RT_OFF = 7;
constexpr int32_t CAP_COMPOSE_EFFECTS = 32;

// RichTap char device ioctls (from haptic.ko)
#define RICHTAP_SETTING_GAIN _IO('R', 0x05)
#define RICHTAP_RTP_MODE     _IO('R', 0x09)
#define RICHTAP_STREAM_MODE  _IO('R', 0x0A)
#define RICHTAP_STOP_MODE    _IO('R', 0x12)
constexpr int kRtpOneShotMax = 1600;  // larger RTP_MODE writes fail at the i2c layer
constexpr int kFs = 24000;

struct Wave { const int8_t* d; int n; };
#define W(x) Wave{x, (int)sizeof(x)}
// indexed by CompositePrimitive (0 = NOOP)
const Wave kPrim[9] = {Wave{nullptr, 0}, W(PRIM_CLICK), W(PRIM_THUD), W(PRIM_SPIN), W(PRIM_QUICK_RISE),
                       W(PRIM_SLOW_RISE), W(PRIM_QUICK_FALL), W(PRIM_TICK), W(PRIM_LOW_TICK)};
// indexed by marker effect code; must match MARKER_ORDER in build.py
const Wave kEff[7] = {W(EFF_CLICK), W(EFF_DOUBLE_CLICK), W(EFF_TICK), W(EFF_THUD), W(EFF_POP),
                      W(EFF_HEAVY_CLICK), W(EFF_TEXTURE_TICK)};
const float kTierScale[3] = {0.70f, 0.85f, 1.0f};   // touch strength weak/default/strong

AIBinder* gOrigVib = nullptr;
AIBinder* gOrigRt = nullptr;
AIBinder_Class* gCbClass = nullptr;

class Player {
  public:
    // protect: Nothing reports every prebaked effect as 30 ms long and sends stop/off right after,
    // which would cut DOUBLE_CLICK or THUD. Stops are ignored until the waveform has played (plus
    // 40 ms of chip start latency); a new effect still replaces it at once.
    void play(std::vector<int8_t> pcm, AIBinder* cb, bool protect = false) {
        std::lock_guard<std::mutex> l(m_);
        if (cb_) AIBinder_decStrong(cb_);
        auto now = std::chrono::steady_clock::now();
        protectUntil_ = protect ? now + std::chrono::microseconds((long long)pcm.size() * 1000000 / kFs) +
                                          std::chrono::milliseconds(40)
                                : now;
        pcm_ = std::move(pcm); cb_ = cb; gen_++; pending_ = true;
        cv_.notify_one();
    }
    bool isProtected() {
        std::lock_guard<std::mutex> l(m_);
        return std::chrono::steady_clock::now() < protectUntil_;
    }
    void stop() {
        std::lock_guard<std::mutex> l(m_);
        if (std::chrono::steady_clock::now() < protectUntil_) return;
        gen_++; pending_ = false;
        if (cb_) { AIBinder_decStrong(cb_); cb_ = nullptr; }
        if (fd() >= 0) ioctl(fd(), RICHTAP_STOP_MODE, 0);
    }
    void start() { std::thread([this] { loop(); }).detach(); }

  private:
    int fd() {
        if (fd_ < 0) {
            const char* p = getenv("RICHTAP_DEVICE_PATH");
            fd_ = open(p && *p ? p : "/dev/aw86927_haptic", O_RDWR | O_CLOEXEC);
            if (fd_ < 0) LOGE("open richtap dev failed");
        }
        return fd_;
    }
    void loop() {
        // the driver copies its whole RTP buffer from user space, whatever the length field says
        static int8_t buf[16000];
        for (;;) {
            std::vector<int8_t> pcm; AIBinder* cb; uint64_t gen;
            {
                std::unique_lock<std::mutex> l(m_);
                cv_.wait(l, [this] { return pending_; });
                pending_ = false; pcm.swap(pcm_); cb = cb_; cb_ = nullptr; gen = gen_;
            }
            auto t0 = std::chrono::steady_clock::now();
            bool cancelled = false;
            if (fd() >= 0 && !pcm.empty()) {
                ioctl(fd(), RICHTAP_SETTING_GAIN, 0x80);
                // Bursts separated by >= 10 ms of silence are played on their own schedule: a
                // single stream across the gap can underrun (the chip drops to standby) and lose
                // the second click. Short bursts go out as one RTP_MODE write, longer ones through
                // the stream ring; a write after a stream stops the stream worker first.
                std::vector<std::pair<size_t, size_t>> bursts;
                size_t i = 0, n = pcm.size();
                while (i < n) {
                    while (i < n && pcm[i] == 0) i++;
                    if (i >= n) break;
                    size_t s = i, last = i, zeros = 0;
                    for (; i < n; i++) {
                        if (pcm[i] != 0) { last = i; zeros = 0; }
                        else if (++zeros >= (size_t)kFs / 100) break;
                    }
                    bursts.emplace_back(s, last + 1);
                }
                bool afterStream = false;
                lastEnd = t0;
                for (size_t k = 0; k < bursts.size(); k++) {
                    const auto& b = bursts[k];
                    std::this_thread::sleep_until(t0 + std::chrono::microseconds(
                        (long long)b.first * 1000000 / kFs));
                    if (gen != gen_.load()) { cancelled = true; break; }
                    int len = (int)(b.second - b.first);
                    if (len <= kRtpOneShotMax) {
                        if (afterStream) { ioctl(fd(), RICHTAP_STOP_MODE, 0); afterStream = false; }
                        memcpy(buf, &len, 4);
                        memcpy(buf + 4, pcm.data() + b.first, len);
                        if (ioctl(fd(), RICHTAP_RTP_MODE, buf) < 0) LOGE("RTP_MODE failed");
                        // the chip starts ~10 ms after the ioctl
                        lastEnd = std::chrono::steady_clock::now() +
                                  std::chrono::microseconds((long long)len * 1000000 / kFs + 10000);
                    } else {
                        std::vector<int8_t> part(pcm.begin() + b.first, pcm.begin() + b.second);
                        if (!stream(part, gen, k + 1 == bursts.size())) { cancelled = true; break; }
                        afterStream = true;
                    }
                }
            }
            if (cb) {
                // The framework answers onComplete with off(), so it is sent only once the last
                // burst has really played. The wait ends early when a newer effect arrives, or
                // that effect would start late and be cut by its own off().
                auto done = t0 + std::chrono::microseconds((long long)pcm.size() * 1000000 / kFs);
                if (lastEnd > done) done = lastEnd;
                done += std::chrono::milliseconds(25);
                while (!cancelled && gen == gen_.load() && std::chrono::steady_clock::now() < done)
                    std::this_thread::sleep_for(std::chrono::milliseconds(2));
                if (!cancelled && gen == gen_.load()) notify(cb);
                AIBinder_decStrong(cb);
            }
        }
    }
    // RichTap stream mode (from haptic.ko): the mmap is 16 ring buffers of 1024 bytes,
    //   { u8 status; u8 bit; i16 len; u32 rsv; u64 kernel_next; u64 user_next; u8 data[1000] }
    // STREAM_MODE marks them all free (0xFF) and starts the kernel worker, which plays buffers in
    // ring order once marked valid (0x55) and frees them again; 0xAA ends the stream.
    bool stream(const std::vector<int8_t>& in, uint64_t gen, bool pad = true) {
        constexpr int kBufs = 16, kBufSz = 1024, kData = 1000;
        // trailing silence, or the end marker can cut the tail
        std::vector<int8_t> pcm(in);
        if (pad) pcm.insert(pcm.end(), kData, 0);
        if (!ring_) {
            void* p = mmap(nullptr, kBufs * kBufSz, PROT_READ | PROT_WRITE, MAP_SHARED, fd(), 0);
            if (p == MAP_FAILED) { LOGE("stream mmap failed: %s", strerror(errno)); return false; }
            ring_ = (volatile uint8_t*)p;
        }
        if (ioctl(fd(), RICHTAP_STREAM_MODE, 0) < 0) { LOGE("STREAM_MODE failed"); return false; }
        size_t off = 0; int idx = 0;
        auto waitFree = [&](volatile uint8_t* b) {
            for (int i = 0; i < 3000 && b[0] == 0x55; i++) {         // <= ~3 s
                if (gen != gen_.load()) return false;
                std::this_thread::sleep_for(std::chrono::microseconds(500));
            }
            return b[0] != 0x55;
        };
        // The kernel prefills exactly kPrefill bytes before starting and may lose the rest of a
        // buffer that straddles that point, so the first buffers end exactly on it.
        constexpr size_t kPrefill = 2048;
        while (off < pcm.size()) {
            volatile uint8_t* b = ring_ + (idx % kBufs) * kBufSz;
            if (!waitFree(b)) { ioctl(fd(), RICHTAP_STOP_MODE, 0); return false; }
            size_t room = kData;
            if (off < kPrefill) room = std::min<size_t>(kData, kPrefill - off);
            int16_t n = (int16_t)std::min<size_t>(room, pcm.size() - off);
            memcpy((void*)(b + 0x18), pcm.data() + off, n);
            *(volatile int16_t*)(b + 2) = n;
            __atomic_thread_fence(__ATOMIC_RELEASE);
            b[0] = 0x55;
            off += n; idx++;
        }
        volatile uint8_t* end = ring_ + (idx % kBufs) * kBufSz;
        if (waitFree(end)) { __atomic_thread_fence(__ATOMIC_RELEASE); end[0] = 0xAA; }
        return true;
    }
    volatile uint8_t* ring_ = nullptr;
    std::chrono::steady_clock::time_point lastEnd{};

    static void notify(AIBinder* cb) {
        if (!AIBinder_associateClass(cb, gCbClass)) { LOGE("callback class mismatch"); return; }
        AParcel* in = nullptr; AParcel* out = nullptr;
        if (AIBinder_prepareTransaction(cb, &in) != STATUS_OK) return;
        AIBinder_transact(cb, 1 /*onComplete*/, &in, &out, FLAG_ONEWAY);
        if (out) AParcel_delete(out);
    }
    std::mutex m_; std::condition_variable cv_;
    std::vector<int8_t> pcm_; AIBinder* cb_ = nullptr; bool pending_ = false;
    std::chrono::steady_clock::time_point protectUntil_{};
    std::atomic<uint64_t> gen_{0};
    int fd_ = -1;
};
Player gPlayer;

// phm.conf, written by tune.sh and re-read whenever it changes:
//   gain_eff, gain_prim  gain for prebaked effects / composition primitives
//   sat                  tanh drive toward a square wave (0 = original shape)
//   ramp_mode            launcher hold ramp: rise (f0 swell from zero), ticks (LOW_TICK train from
//                        zero), steps (compressed ticks), orig (as sent), off
//   ramp_ms, ramp_gain, ramp_curve   ramp length, peak 0..1, envelope exponent
struct Conf {
    float gainEff = 1.f, gainPrim = 1.f, sat = 2.2f;
    char rampMode[8] = "rise";
    float rampMs = 380.f, rampGain = 0.75f, rampCurve = 2.2f;
};
Conf gConf;
long long gConfMtime = 0;
std::mutex gConfMutex;
constexpr const char* kConfPath = "/vendor/dsp/lost+found/phm.conf";

Conf conf() {
    std::lock_guard<std::mutex> l(gConfMutex);
    struct stat st;
    static bool warned = false;
    if (stat(kConfPath, &st) != 0) {
        if (!warned) { LOGE("conf stat failed: %s", strerror(errno)); warned = true; }
        return gConf;
    }
    long long mt = (long long)st.st_mtim.tv_sec * 1000000000LL + st.st_mtim.tv_nsec + st.st_size;
    if (mt != gConfMtime) {
        gConfMtime = mt;
        Conf c;
        if (FILE* f = fopen(kConfPath, "re")) {
            char line[128];
            while (fgets(line, sizeof line, f)) {
                float v;
                if (sscanf(line, "gain_eff=%f", &v) == 1) c.gainEff = v;
                else if (sscanf(line, "gain_prim=%f", &v) == 1) c.gainPrim = v;
                else if (sscanf(line, "sat=%f", &v) == 1) c.sat = v;
                else if (sscanf(line, "ramp_ms=%f", &v) == 1) c.rampMs = v;
                else if (sscanf(line, "ramp_gain=%f", &v) == 1) c.rampGain = v;
                else if (sscanf(line, "ramp_curve=%f", &v) == 1) c.rampCurve = v;
                else if (sscanf(line, "ramp_mode=%7s", c.rampMode) == 1) {}
            }
            fclose(f);
        }
        gConf = c;
        if (c.rampMs < 40.f) c.rampMs = 40.f;
        if (c.rampMs > 1500.f) c.rampMs = 1500.f;
        if (c.rampGain < 0.f) c.rampGain = 0.f;
        if (c.rampGain > 1.f) c.rampGain = 1.f;
        if (c.rampCurve < 0.3f) c.rampCurve = 0.3f;
        if (c.rampCurve > 5.f) c.rampCurve = 5.f;
        LOGI("conf: gain_eff=%.2f gain_prim=%.2f sat=%.2f ramp=%s/%.0fms/%.2f/^%.1f", c.gainEff,
             c.gainPrim, c.sat, c.rampMode, c.rampMs, c.rampGain, c.rampCurve);
    }
    return gConf;
}

// ov: per-composition gain/sat override, nullptr = phm.conf
void appendWave(std::vector<int8_t>& v, const Wave& w, float scale, bool prim = false,
                const Conf* ov = nullptr) {
    if (scale > 1.f) scale = 1.f;
    if (scale < 0.f) scale = 0.f;
    Conf c = ov ? *ov : conf();
    // this LRA barely responds at low amplitude, so primitive scales get a sqrt curve
    if (prim) scale = sqrtf(scale);
    float g = scale * (prim ? c.gainPrim : c.gainEff);
    float norm = c.sat > 0.01f ? tanhf(c.sat) : 1.f;
    for (int i = 0; i < w.n; i++) {
        float x = w.d[i] / 127.f * g;
        float y = c.sat > 0.01f ? tanhf(c.sat * x) / norm : x;
        if (y > 1.f) y = 1.f;
        if (y < -1.f) y = -1.f;
        v.push_back((int8_t)lrintf(y * 127.f));
    }
}

// ---------------------------------------------------------------- forwarding
binder_status_t forward(AIBinder* target, transaction_code_t code, const AParcel* in, int32_t start,
                        AParcel* out, binder_flags_t flags) {
    AParcel* fin = nullptr; AParcel* fout = nullptr;
    binder_status_t st = AIBinder_prepareTransaction(target, &fin);
    if (st != STATUS_OK) return st;
    int32_t size = AParcel_getDataSize(in) - start;
    if (size > 0) AParcel_appendFrom(in, fin, start, size);
    st = AIBinder_transact(target, code, &fin, &fout, flags);
    if (st == STATUS_OK && fout && out) AParcel_appendFrom(fout, out, 0, AParcel_getDataSize(fout));
    if (fout) AParcel_delete(fout);
    return st;
}

binder_status_t writeOk(AParcel* out) {
    AStatus* s = AStatus_newOk();
    binder_status_t st = AParcel_writeStatusHeader(out, s);
    AStatus_delete(s);
    return st;
}

int32_t origCapabilities() {
    AParcel* fin = nullptr; AParcel* fout = nullptr; int32_t caps = 0;
    if (AIBinder_prepareTransaction(gOrigVib, &fin) != STATUS_OK) return 0;
    if (AIBinder_transact(gOrigVib, TX_GET_CAPABILITIES, &fin, &fout, 0) == STATUS_OK && fout) {
        AStatus* s = nullptr;
        if (AParcel_readStatusHeader(fout, &s) == STATUS_OK && AStatus_isOk(s)) AParcel_readInt32(fout, &caps);
        if (s) AStatus_delete(s);
    }
    if (fout) AParcel_delete(fout);
    return caps;
}

// compose(in CompositeEffect[] composite, in IVibratorCallback callback)
binder_status_t doCompose(const AParcel* in, AParcel* out) {
    int32_t count = 0;
    if (AParcel_readInt32(in, &count) != STATUS_OK || count < 0 || count > 1024) return STATUS_BAD_VALUE;
    struct El { int32_t delay, prim; float scale; };
    std::vector<El> els;
    for (int i = 0; i < count; i++) {
        int32_t a = 0;
        AParcel_readInt32(in, &a);
        int32_t start = AParcel_getDataPosition(in), size = a;
        if (a == 1) {                       // non-null marker of a parcelable array element
            int32_t s2 = 0; AParcel_readInt32(in, &s2);
            start = AParcel_getDataPosition(in); size = s2;
        }
        El e{0, 0, 1.f};
        AParcel_readInt32(in, &e.delay); AParcel_readInt32(in, &e.prim); AParcel_readFloat(in, &e.scale);
        AParcel_setDataPosition(in, start - 4 + size);   // skip unknown trailing fields
        els.push_back(e);
    }
    // The launcher's nav handle hold cue is 50 back-to-back LOW_TICKs scaled 0..1. It starts on
    // every nav handle touch and is cancelled when the finger leaves; ramp_* decides how it plays.
    bool ramp = els.size() >= 20;
    for (const El& e : els) if (e.prim != 8 /*LOW_TICK*/ || e.delay != 0) { ramp = false; break; }
    if (ramp) {
        Conf c = conf();
        std::string mode = c.rampMode;
        AIBinder* rcb = nullptr;
        if (mode != "orig") {
            AParcel_readStrongBinder(in, &rcb);
            std::vector<int8_t> pcm;
            size_t n = (size_t)(c.rampMs * kFs / 1000.f);
            if (mode == "rise") {
                // f0 sine with a (t/T)^curve envelope and a 4 ms fade-out
                const float f0 = 174.5f, pi2 = 6.2831853f;
                float drive = c.sat > 0.01f ? c.sat * 0.5f : 0.f, norm = drive > 0 ? tanhf(drive) : 1.f;
                size_t fade = kFs / 250;
                for (size_t k = 0; k < n; k++) {
                    float t = (float)k / n;
                    float env = c.rampGain * powf(t, c.rampCurve);
                    if (k + fade > n) env *= (float)(n - k) / fade;
                    if (env * 127.f < 1.5f && k * 2 < n) env = 0.f;
                    float x = env * sinf(pi2 * f0 * k / kFs);
                    float y = drive > 0 ? tanhf(drive * x) / norm : x;
                    pcm.push_back((int8_t)lrintf(fmaxf(-1.f, fminf(1.f, y)) * 127.f));
                }
            } else if (mode == "ticks" || mode == "steps") {
                size_t keep = n / (size_t)kPrim[8].n;
                if (keep < 2) keep = 2;
                for (size_t k = 0; k < keep; k++) {
                    float t = (float)k / (keep - 1);
                    if (mode == "ticks") {
                        Conf tc = c; tc.gainEff = 1.f;
                        appendWave(pcm, kPrim[8], c.rampGain * powf(t, c.rampCurve), false, &tc);
                    } else {
                        appendWave(pcm, kPrim[8], els[k * (els.size() - 1) / (keep - 1)].scale, true);
                    }
                }
            }
            LOGI("compose n=%d ramp %s %zu samples", count, c.rampMode, pcm.size());
            gPlayer.play(std::move(pcm), rcb);
            return writeOk(out);
        }
    }
    // Per-action engine parameters arrive as NOOP primitives whose delay is a code, not a pause:
    // 500..799 -> gain = (d-500)/100, 800..999 -> sat = (d-800)/40.
    Conf ov = conf();
    bool hasOv = false;
    {
        std::vector<El> r;
        for (const El& e : els) {
            if (e.prim == 0 && e.delay >= 500 && e.delay < 1000) {
                if (e.delay < 800) ov.gainPrim = (e.delay - 500) / 100.f;
                else ov.sat = (e.delay - 800) / 40.f;
                hasOv = true;
            } else {
                r.push_back(e);
            }
        }
        els.swap(r);
    }
    std::vector<int8_t> pcm;
    for (const El& e : els) {
        if (e.delay > 0) pcm.insert(pcm.end(), (size_t)e.delay * kFs / 1000, 0);
        if (e.prim > 0 && e.prim < 9) appendWave(pcm, kPrim[e.prim], e.scale, true, hasOv ? &ov : nullptr);
    }
    if (hasOv) LOGI("compose override gain=%.2f sat=%.2f", ov.gainPrim, ov.sat);
    AIBinder* cb = nullptr;
    AParcel_readStrongBinder(in, &cb);
    LOGI("compose n=%d%s samples=%zu", count, ramp ? " (ramp orig)" : "", pcm.size());
    gPlayer.play(std::move(pcm), cb);
    return writeOk(out);
}

// ---------------------------------------------------------------- IVibrator wrapper
binder_status_t vibTransact(AIBinder*, transaction_code_t code, const AParcel* in, AParcel* out) {
    int32_t start = AParcel_getDataPosition(in);
    switch (code) {
        case TX_GET_CAPABILITIES: {
            int32_t caps = origCapabilities() | CAP_COMPOSE_EFFECTS;
            writeOk(out);
            return AParcel_writeInt32(out, caps);
        }
        case TX_GET_PRIMITIVES: {
            int32_t p[9] = {0, 1, 2, 3, 4, 5, 6, 7, 8};
            writeOk(out);
            return AParcel_writeInt32Array(out, p, 9);
        }
        case TX_GET_PRIMITIVE_DURATION: {
            int32_t prim = 0; AParcel_readInt32(in, &prim);
            int32_t ms = (prim > 0 && prim < 9) ? kPrim[prim].n * 1000 / kFs : 0;
            writeOk(out);
            return AParcel_writeInt32(out, ms);
        }
        case TX_GET_DELAY_MAX: writeOk(out); return AParcel_writeInt32(out, 1000);
        case TX_GET_SIZE_MAX:  writeOk(out); return AParcel_writeInt32(out, 64);
        case TX_COMPOSE:       return doCompose(in, out);
        case TX_OFF:
            if (gPlayer.isProtected()) return writeOk(out);
            gPlayer.stop();
            break;
        case TX_ON: case TX_PERFORM: gPlayer.stop(); break;
        default: break;
    }
    return forward(gOrigVib, code, in, start, out, 0);
}

// ---------------------------------------------------------------- RichTap wrapper
binder_status_t rtTransact(AIBinder*, transaction_code_t code, const AParcel* in, AParcel* out) {
    int32_t start = AParcel_getDataPosition(in);
    if (code == RT_PERFORM_HE) {
        int32_t looper, interval, amp, freq, n = 0, h[5] = {0};
        AParcel_readInt32(in, &looper); AParcel_readInt32(in, &interval);
        AParcel_readInt32(in, &amp); AParcel_readInt32(in, &freq);
        AParcel_readInt32(in, &n);
        for (int i = 0; i < n && i < 5; i++) AParcel_readInt32(in, &h[i]);
        // slider step marker (Nothing's Volume_change.he): frequency 94 + tier
        if (n >= 5 && h[0] == 1 && h[2] == 0 && h[3] == 1 && h[4] >= 94 && h[4] <= 96) {
            std::vector<int8_t> pcm;
            appendWave(pcm, kPrim[8], 0.55f * kTierScale[h[4] - 94], true);
            gPlayer.play(std::move(pcm), nullptr);
            return STATUS_OK;
        }
        if (n >= 5 && h[3] != 1) LOGI("performHe passthrough n=%d [%d %d %d %d %d]", n, h[0], h[1], h[2], h[3], h[4]);
        // marker: [1, type, time 0, intensity 1, frequency 70 + tier*8 + effect]
        if (n >= 5 && h[0] == 1 && h[2] == 0 && h[3] == 1 && h[4] >= 70 && h[4] < 94) {
            int code8 = h[4] - 70, tier = code8 / 8, eff = code8 % 8;
            if (eff < 7) {
                std::vector<int8_t> pcm;
                appendWave(pcm, kEff[eff], kTierScale[tier] * (amp > 0 && amp < 255 ? amp / 255.f : 1.f));
                LOGI("prebaked marker eff=%d tier=%d samples=%zu", eff, tier, pcm.size());
                gPlayer.play(std::move(pcm), nullptr, true);
                return STATUS_OK;
            }
        }
    } else if (code == RT_STOP || code == RT_OFF) {
        if (gPlayer.isProtected()) return writeOk(out);
        gPlayer.stop();
    }
    return forward(gOrigRt, code, in, start, out, code == RT_PERFORM_HE ? FLAG_ONEWAY : 0);
}

void* onCreate(void* a) { return a; }
void onDestroy(void*) {}
binder_status_t cbTransact(AIBinder*, transaction_code_t, const AParcel*, AParcel*) { return STATUS_UNKNOWN_TRANSACTION; }

}  // namespace

// ---------------------------------------------------------------- the interposed symbol
extern "C" __attribute__((visibility("default")))
binder_status_t AServiceManager_addService(AIBinder* binder, const char* instance) {
    using Fn = binder_status_t (*)(AIBinder*, const char*);
    static Fn real = (Fn)dlsym(RTLD_NEXT, "AServiceManager_addService");
    if (!real) return STATUS_UNKNOWN_ERROR;
    if (!instance || strcmp(instance, kVibInstance) != 0 || getenv("PHM_DISABLE")) return real(binder, instance);

    LOGI("intercepting %s", instance);
    gOrigVib = binder;
    AIBinder_incStrong(gOrigVib);
    AIBinder* ext = nullptr;
    AIBinder_getExtension(binder, &ext);
    gOrigRt = ext;

    gCbClass = AIBinder_Class_define(kCbDesc, onCreate, onDestroy, cbTransact);
    AIBinder_Class* vibClass = AIBinder_Class_define(kVibDesc, onCreate, onDestroy, vibTransact);
    AIBinder* ours = AIBinder_new(vibClass, nullptr);
    if (!ours) { LOGE("AIBinder_new failed, using stock"); return real(binder, instance); }
    if (gOrigRt) {
        AIBinder_Class* rtClass = AIBinder_Class_define(kRtDesc, onCreate, onDestroy, rtTransact);
        AIBinder* rt = AIBinder_new(rtClass, nullptr);
        if (rt) {
            if (AIBinder_markVintfStability) AIBinder_markVintfStability(rt);
            AIBinder_setExtension(ours, rt);
        }
    }
    if (AIBinder_markVintfStability) AIBinder_markVintfStability(ours);
    gPlayer.start();
    binder_status_t st = real(ours, instance);
    LOGI("registered shim IVibrator: %d (richtap ext %s)", st, gOrigRt ? "wrapped" : "none");
    if (st != STATUS_OK) { LOGE("shim registration failed, falling back to stock"); return real(binder, instance); }
    return st;
}
