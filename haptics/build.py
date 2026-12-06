#!/usr/bin/env python3
"""Builds the pixel-haptics-metroid KernelSU module.

  python -I build.py            -> dist/pixel-haptics-metroid-<ver>.zip   (PHM_OUT overrides dist/)

Build hal/ (build_hal.sh) first. A signing key is created on the first run and reused after that.

Contents:
  * richtapresources/  RichTap prebaked patterns, used when the HAL shim is not loaded
  * richtapmarkers/    marker patterns the shim recognises and plays as Pixel PCM
  * overlay/PixelHapticsMetroid.apk  static framework RRO (text-handle haptics, back-gesture
    click), locked to BUILD_INCREMENTAL
  * hal/  the phmvib shim, its exec wrapper and the stock HAL hash
  * presets/  built-in WebUI presets (module/presets/*.json)
  * the WebUI and shell scripts with sha256 guards and a revert path

No Android SDK needed: AXML, ARSC, zip and APK v2 signing are written by hand below; the only
dependency is the `cryptography` package.
"""
import hashlib, io, json, os, struct, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
OUT_DIR = os.environ.get("PHM_OUT", os.path.join(HERE, "dist"))
VERSION = "v1.0"
VERSION_CODE = 100
BUILD_INCREMENTAL = "2609242115"
OVERLAY_PKG = "com.pixelhaptics.metroid.overlay"

# --------------------------------------------------------------------------------------
# 1. Fallback patterns (RichTap HE v1): times in ms, Intensity/Frequency 0..100. A transient is
#    a fixed ~20-24 ms braked pulse and Frequency is its sharpness.
# --------------------------------------------------------------------------------------
def T(t, i, f):
    return {"Event": {"Type": "transient", "RelativeTime": t,
                      "Parameters": {"Intensity": i, "Frequency": f}}}

def C(t, dur, i, f, curve):
    return {"Event": {"Type": "continuous", "RelativeTime": t, "Duration": dur,
                      "Parameters": {"Intensity": i, "Frequency": f,
                                     "Curve": [{"Time": a, "Intensity": b, "Frequency": c}
                                               for a, b, c in curve]}}}

# Patterns are the "strong" tier; lower tiers only scale intensity. Frequency stays in the
# 48-66 band, close to the LRA resonance (~175 Hz), or the effects feel weak.
PATTERNS = {
    "click":        [T(0, 100, 58)],
    "tick":         [T(0, 82, 64)],
    "texture_tick": [T(0, 58, 66)],
    "pop":          [T(0, 100, 66)],
    "heavy_click":  [T(0, 100, 48), T(26, 90, 52)],
    "double_click": [T(0, 100, 58), T(80, 100, 58)],
    "thud":         [T(0, 100, 48), T(28, 88, 50), T(58, 64, 52), T(90, 40, 54)],
}
TIERS = {"strong": 1.0, "default": 0.88, "weak": 0.72}
# Framework haptic-feedback remaps (RRO haptic_feedback_customization.xml): the back gesture
# (GESTURE_THRESHOLD_ACTIVATE) plays CLICK instead of TICK, which is too light on this LRA.
HAPTIC_CUSTOM = [
    (23, "predefined-effect", [("name", "click")]),
]
# marker effect codes, must match kEff[] in hal/phmvib.cpp
MARKER_ORDER = ("click", "double_click", "tick", "thud", "pop", "heavy_click", "texture_tick")
MIN_INTENSITY = {"texture_tick": 40}

def he_json(name, scale):
    pat = json.loads(json.dumps(PATTERNS[name]))
    for e in pat:
        p = e["Event"]["Parameters"]
        p["Intensity"] = max(MIN_INTENSITY.get(name, 1), min(100, round(p["Intensity"] * scale)))
    doc = {"Metadata": {"Version": 1, "Created": "2026-11-28",
                        "Description": "pixel-haptics-metroid %s %s" % (VERSION, name)},
           "Pattern": pat}
    return (json.dumps(doc, indent=4) + "\n").encode()

# --------------------------------------------------------------------------------------
# 2. Binary XML / resources.arsc writers
# --------------------------------------------------------------------------------------
def pad4(b):
    return b + b"\0" * (-len(b) % 4)

def string_pool(strings, utf8):
    data = b""; offs = []
    for s in strings:
        offs.append(len(data))
        if utf8:
            e = s.encode("utf-8")
            assert len(s) < 128 and len(e) < 128
            data += bytes([len(s), len(e)]) + e + b"\0"
        else:
            e = s.encode("utf-16-le")
            data += struct.pack("<H", len(s)) + e + b"\0\0"
    data = pad4(data)
    hdr = 28
    start = hdr + 4 * len(strings)
    body = struct.pack("<%dI" % len(strings), *offs) + data
    return struct.pack("<HHIIIIII", 1, hdr, hdr + len(body), len(strings), 0,
                       0x100 if utf8 else 0, start, 0) + body

ANDROID_NS = "http://schemas.android.com/apk/res/android"
ATTR_IDS = {"hasCode": 0x0101000c, "priority": 0x0101001c, "targetPackage": 0x01010021,
            "minSdkVersion": 0x0101020c, "versionCode": 0x0101021b, "versionName": 0x0101021c,
            "targetSdkVersion": 0x01010270, "isStatic": 0x0101055a,
            "requiredSystemPropertyName": 0x01010565, "requiredSystemPropertyValue": 0x01010566}
T_REF, T_STRING, T_INT_DEC, T_BOOL = 0x01, 0x03, 0x10, 0x12
T_ARRAY = "array"

class Ref(int):
    """Resource reference (@type/name) as an AXML attribute value."""

def axml(root):
    """root = (tag, [(is_android, name, value)], [children]); value: str | int | bool"""
    # collect strings: android attr names first (in resource-map order)
    names = []
    def walk(n):
        for a in n[1]:
            if a[0] and a[1] not in names: names.append(a[1])
        for c in n[2]: walk(c)
    walk(root)
    names.sort(key=lambda x: ATTR_IDS[x])
    strings = list(names)
    def idx(s):
        if s not in strings: strings.append(s)
        return strings.index(s)
    uses_ns = bool(names)
    if uses_ns: idx("android"); idx(ANDROID_NS)
    def collect(n):
        idx(n[0])
        for a in n[1]:
            idx(a[1])
            if isinstance(a[2], str): idx(a[2])
        for c in n[2]: collect(c)
    collect(root)
    nodes = b""
    def node(t, ext):
        return struct.pack("<HHIIi", t, 16, 16 + len(ext), 1, -1) + ext
    if uses_ns:
        nodes += node(0x100, struct.pack("<ii", idx("android"), idx(ANDROID_NS)))
    def emit(n):
        nonlocal nodes
        attrs = sorted(n[1], key=lambda a: (0, ATTR_IDS[a[1]]) if a[0] else (1, a[1]))
        ab = b""
        for is_and, name, v in attrs:
            ns = idx(ANDROID_NS) if is_and else -1
            if isinstance(v, bool): raw, vt, vd = -1, T_BOOL, 0xffffffff if v else 0
            elif isinstance(v, Ref): raw, vt, vd = -1, T_REF, int(v)
            elif isinstance(v, int): raw, vt, vd = -1, T_INT_DEC, v
            else: raw, vt, vd = idx(v), T_STRING, idx(v)
            ab += struct.pack("<iiiHBBI", ns, idx(name), raw, 8, 0, vt, vd)
        ext = struct.pack("<iiHHHHHH", -1, idx(n[0]), 20, 20, len(attrs), 0, 0, 0) + ab
        nodes += node(0x102, ext)
        for c in n[2]: emit(c)
        nodes += node(0x103, struct.pack("<ii", -1, idx(n[0])))
    emit(root)
    if uses_ns:
        nodes += node(0x101, struct.pack("<ii", idx("android"), idx(ANDROID_NS)))
    sp = string_pool(strings, utf8=False)
    rm = b""
    if names:
        ids = [ATTR_IDS[n] for n in names]
        rm = struct.pack("<HHI", 0x180, 8, 8 + 4 * len(ids)) + struct.pack("<%dI" % len(ids), *ids)
    body = sp + rm + nodes
    return struct.pack("<HHI", 3, 8, 8 + len(body)) + body

def arsc(pkg_name, types):
    """types = [(type_name, [(key, data_type, value)])] -> resources.arsc
    value: a string for T_STRING, a list of strings for T_ARRAY, otherwise the raw data word."""
    gstrings = []
    for _, ents in types:
        for _, vt, v in ents:
            for sv in (v if vt == T_ARRAY else [v] if vt == T_STRING else []):
                if sv not in gstrings: gstrings.append(sv)
    typestr = string_pool([t for t, _ in types], utf8=True)
    keys = [k for _, ents in types for k, _, _ in ents]
    keystr = string_pool(keys, utf8=True)
    chunks = b""
    for tid, (tname, ents) in enumerate(types, 1):
        n = len(ents)
        spec = struct.pack("<HHIBBHI", 0x202, 16, 16 + 4 * n, tid, 0, 0, n) + b"\0" * (4 * n)
        config = struct.pack("<I", 64) + b"\0" * 60
        hdr = 20 + 64
        entries = b""; offs = []
        for k, vt, v in ents:
            offs.append(len(entries))
            if vt == T_ARRAY:
                entries += struct.pack("<HHIII", 16, 1, keys.index(k), 0, len(v))
                for i, sv in enumerate(v):
                    entries += struct.pack("<I", 0x02000000 + i) + struct.pack("<HBBI", 8, 0, T_STRING, gstrings.index(sv))
                continue
            data = gstrings.index(v) if vt == T_STRING else v
            entries += struct.pack("<HHI", 8, 0, keys.index(k)) + struct.pack("<HBBI", 8, 0, vt, data)
        estart = hdr + 4 * n
        tbody = struct.pack("<%dI" % n, *offs) + entries
        typ = struct.pack("<HHIBBHII", 0x201, hdr, hdr + len(tbody), tid, 0, 0, n, estart) + config + tbody
        chunks += spec + typ
    name = pkg_name.encode("utf-16-le")[:254].ljust(256, b"\0")
    phdr = 288
    pkg_body = typestr + keystr + chunks
    pkg = struct.pack("<HHII", 0x200, phdr, phdr + len(pkg_body), 0x7f) + name + \
        struct.pack("<IIIII", phdr, len(types), phdr + len(typestr), len(keys), 0) + pkg_body
    g = string_pool(gstrings, utf8=True)
    body = g + pkg
    return struct.pack("<HHII", 2, 12, 12 + len(body), 1) + body

# --------------------------------------------------------------------------------------
# 3. Minimal zip writer (stored, 4-byte aligned) + APK Signature Scheme v2
# --------------------------------------------------------------------------------------
def zip_stored(files):
    out = b""; cd = b""
    for name, data in files:
        nb = name.encode()
        crc = zipfile.crc32(data) & 0xffffffff
        off = len(out)
        extra_len = (-(off + 30 + len(nb))) % 4
        lh = struct.pack("<IHHHHHIIIHH", 0x04034b50, 10, 0, 0, 0, 0x21, crc, len(data), len(data),
                         len(nb), extra_len) + nb + b"\0" * extra_len
        out += lh + data
        cd += struct.pack("<IHHHHHHIIIHHHHHII", 0x02014b50, 10, 10, 0, 0, 0, 0x21, crc, len(data),
                          len(data), len(nb), 0, 0, 0, 0, 0, off) + nb
    eocd = struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, len(files), len(files), len(cd), len(out), 0)
    return out, cd, eocd

def v2_sign(entries, cd, eocd, key, cert_der):
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import padding
    def chunks_digest(sections):
        ds = []
        for s in sections:
            for i in range(0, len(s), 1 << 20):
                c = s[i:i + (1 << 20)]
                ds.append(hashlib.sha256(b"\xa5" + struct.pack("<I", len(c)) + c).digest())
        return hashlib.sha256(b"\x5a" + struct.pack("<I", len(ds)) + b"".join(ds)).digest()
    lp = lambda b: struct.pack("<I", len(b)) + b
    digest = chunks_digest([entries, cd, eocd])     # eocd cd-offset == len(entries) here
    ALG = 0x0103                                     # RSASSA-PKCS1-v1_5 + SHA2-256
    signed_data = lp(lp(struct.pack("<I", ALG) + lp(digest))) + lp(lp(cert_der)) + lp(b"")
    sig = key.sign(signed_data, padding.PKCS1v15(), hashes.SHA256())
    pub = key.public_key().public_bytes(serialization.Encoding.DER,
                                        serialization.PublicFormat.SubjectPublicKeyInfo)
    signer = lp(signed_data) + lp(lp(struct.pack("<I", ALG) + lp(sig))) + lp(pub)
    value = lp(lp(signer))
    pair = struct.pack("<QI", 4 + len(value), 0x7109871a) + value
    size = len(pair) + 8 + 16
    block = struct.pack("<Q", size) + pair + struct.pack("<Q", size) + b"APK Sig Block 42"
    new_eocd = eocd[:16] + struct.pack("<I", len(entries) + len(block)) + eocd[20:]
    return entries + block + cd + new_eocd

def load_key():
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    import datetime
    kp, cp = os.path.join(HERE, "signing_key.pem"), os.path.join(HERE, "signing_cert.der")
    if os.path.exists(kp):
        key = serialization.load_pem_private_key(open(kp, "rb").read(), None)
        return key, open(cp, "rb").read()
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "pixel-haptics-metroid overlay")])
    now = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(0x50484d)
            .not_valid_before(now).not_valid_after(now + datetime.timedelta(days=365 * 30))
            .sign(key, hashes.SHA256()))
    open(kp, "wb").write(key.private_bytes(serialization.Encoding.PEM,
                                           serialization.PrivateFormat.TraditionalOpenSSL,
                                           serialization.NoEncryption()))
    der = cert.public_bytes(serialization.Encoding.DER)
    open(cp, "wb").write(der)
    return key, der

def build_overlay():
    manifest = axml(("manifest", [(True, "versionCode", VERSION_CODE), (True, "versionName", VERSION),
                                  (False, "package", OVERLAY_PKG)], [
        ("uses-sdk", [(True, "minSdkVersion", 31), (True, "targetSdkVersion", 37)], []),
        ("overlay", [(True, "targetPackage", "android"), (True, "priority", 250),
                     (True, "isStatic", True),
                     (True, "requiredSystemPropertyName", "ro.build.version.incremental"),
                     (True, "requiredSystemPropertyValue", BUILD_INCREMENTAL)], []),
        ("application", [(True, "hasCode", False)], []),
    ]))
    # haptic_feedback_customization: HapticFeedbackConstant id -> vibration (VibrationXmlParser)
    def const(cid, effect_tag, attrs):
        return ("constant", [(False, "id", str(cid))], [
            ("vibration-effect", [], [(effect_tag, [(False, k, v) for k, v in attrs], [])])])
    hfc = axml(("haptic-feedback-constants", [], [const(cid, tag, a) for cid, tag, a in HAPTIC_CUSTOM]))
    hfc_path = "res/xml/haptic_feedback_customization.xml"
    res = arsc(OVERLAY_PKG, [("bool", [("config_enableHapticTextHandle", T_BOOL, 0xffffffff)]),
                             ("xml", [("haptic_feedback_customization", T_STRING, hfc_path)])])
    entries, cd, eocd = zip_stored([("AndroidManifest.xml", manifest), ("resources.arsc", res),
                                    (hfc_path, hfc)])
    key, cert = load_key()
    return v2_sign(entries, cd, eocd, key, cert)

# --------------------------------------------------------------------------------------
# 4. Module assembly
# --------------------------------------------------------------------------------------
def collect_files():
    files = {}
    for tier, scale in TIERS.items():
        for name in PATTERNS:
            files["richtapresources/%s/%s.he" % (tier, name)] = he_json(name, scale)
    # marker: one transient, Intensity 1, Frequency 70 + tier*8 + effect
    for ti, tier in enumerate(("weak", "default", "strong")):
        for ei, name in enumerate(MARKER_ORDER):
            doc = {"Metadata": {"Version": 1, "Created": "2026-11-28",
                                "Description": "pixel-haptics-metroid %s marker" % VERSION},
                   "Pattern": [T(0, 1, 70 + ti * 8 + ei)]}
            files["richtapmarkers/%s/%s.he" % (tier, name)] = (json.dumps(doc, indent=4) + "\n").encode()
    files["overlay/PixelHapticsMetroid.apk"] = build_overlay()
    files["stock.sha256"] = open(os.path.join(HERE, "stock.sha256"), "rb").read().replace(b" *", b"  ").replace(b"\r\n", b"\n")
    hal = os.path.join(HERE, "hal")
    files["hal/libphmvib.so"] = open(os.path.join(hal, "libphmvib.so"), "rb").read()
    files["hal/vibwrap"] = open(os.path.join(hal, "vibwrap"), "rb").read()
    files["phm.conf"] = open(os.path.join(hal, "phm.conf"), "rb").read().replace(b"\r\n", b"\n")
    files["hal/stock_svc.sha256"] = open(os.path.join(hal, "stock_svc.sha256"), "rb").read().replace(b"\r\n", b"\n")
    files["module.prop"] = ("id=pixel-haptics-metroid\n"
        "name=Pixel Haptics for Nothing Phone (3)\n"
        "version=%s\nversionCode=%d\nauthor=nnonick\n"
        "description=Pixel 7 haptics engine: real Pixel click/tick/heavy/double waveforms and "
        "all 8 composition primitives played straight into the motor, text-handle "
        "haptics, per-action tuning and presets in the WebUI. Hash-guarded for Nothing OS build %s; "
        "falls back to RichTap patterns.\n"
        % (VERSION, VERSION_CODE, BUILD_INCREMENTAL)).encode()
    for s in ("customize.sh", "post-fs-data.sh", "service.sh", "uninstall.sh", "verify.sh",
              "README.md", "sepolicy.rule", "tune.sh", "webroot/index.html", "webroot/strings.js"):
        if not os.path.exists(os.path.join(HERE, "module", s)):
            continue
        files[s] = open(os.path.join(HERE, "module", s), "rb").read().replace(b"\r\n", b"\n") \
            .replace(b"@BUILD_INCREMENTAL@", BUILD_INCREMENTAL.encode()) \
            .replace(b"@VERSION@", VERSION.encode())
    pdir = os.path.join(HERE, "module", "presets")
    for n in sorted(os.listdir(pdir)) if os.path.isdir(pdir) else []:
        if n.endswith(".json"):
            data = open(os.path.join(pdir, n), "rb").read()
            assert json.loads(data)["format"] == "pixel-haptics-preset", n
            files["presets/" + n] = data
    return files

def main():
    files = collect_files()
    os.makedirs(OUT_DIR, exist_ok=True)
    out = os.path.join(OUT_DIR, "pixel-haptics-metroid-%s.zip" % VERSION)
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for n in sorted(files):
            z.writestr(n, files[n])
    print(out, os.path.getsize(out))

if __name__ == "__main__":
    main()
