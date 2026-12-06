"""Builds PixelHapticsSystemUI.apk (Xposed/LSPosed/Vector module) without the Android SDK:
javac (JDK 17, --release 8) against compile-only Xposed stubs -> d8 (R8 jar) -> APK assembled
and v2-signed with the helpers from ../build.py.

  JDK=<jdk17>/bin R8=<r8.jar> python -I build_xposed.py   -> dist/PixelHapticsSystemUI.apk
"""
import glob, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC_ROOT = os.path.dirname(HERE)
sys.path.insert(0, SRC_ROOT)
import build as B  # noqa: E402

JDK = os.environ.get("JDK") or os.path.join(os.environ.get("JAVA_HOME", ""), "bin")
R8 = os.environ.get("R8", "")
PKG = "com.phm.haptics"
VERSION_CODE, VERSION_NAME = 13, "1.0"
SCOPE = ["com.android.systemui", "android", "com.nothing.launcher"]
OUT = os.path.join(B.OUT_DIR, "PixelHapticsSystemUI.apk")

B.ATTR_IDS.update({"label": 0x01010001, "name": 0x01010003, "value": 0x01010024, "resource": 0x01010025})

def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout, r.stderr); sys.exit(1)

def main():
    exe = ".exe" if os.name == "nt" else ""
    if not os.path.isfile(R8) or not os.path.isfile(os.path.join(JDK, "javac" + exe)):
        sys.exit("set JDK (JDK 17 bin dir) and R8 (path to r8.jar)")
    work = os.path.join(HERE, "out")
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work + "/stubs"); os.makedirs(work + "/classes"); os.makedirs(work + "/dex")
    javac = os.path.join(JDK, "javac" + exe)
    run([javac, "--release", "8", "-nowarn", "-d", work + "/stubs"] +
        glob.glob(HERE + "/stubs/**/*.java", recursive=True))
    run([javac, "--release", "8", "-nowarn", "-cp", work + "/stubs", "-d", work + "/classes"] +
        glob.glob(HERE + "/src/**/*.java", recursive=True))
    classes = glob.glob(work + "/classes/**/*.class", recursive=True)   # module only, no stubs
    run([os.path.join(JDK, "java" + exe), "-cp", R8, "com.android.tools.r8.D8", "--release",
         "--min-api", "31", "--output", work + "/dex"] + classes)
    dex = open(work + "/dex/classes.dex", "rb").read()

    def meta(name, value):
        return ("meta-data", [(True, "name", name), (True, "value", value)], [])
    manifest = B.axml(("manifest", [(True, "versionCode", VERSION_CODE), (True, "versionName", VERSION_NAME),
                                    (False, "package", PKG)], [
        ("uses-sdk", [(True, "minSdkVersion", 31), (True, "targetSdkVersion", 35)], []),
        ("application", [(True, "label", "Pixel Haptics SystemUI")], [
            meta("xposedmodule", True),
            meta("xposeddescription", "Pixel-style haptics for Nothing SystemUI: shade pull, QS tile "
                                      "toggles, brightness/volume slider texture, recents scroll ticks"),
            meta("xposedminversion", 93),
            ("meta-data", [(True, "name", "xposedscope"), (True, "resource", B.Ref(0x7f020000))], []),
        ]),
    ]))
    res = B.arsc(PKG, [("string", [("app_name", B.T_STRING, "Pixel Haptics SystemUI")]),
                       ("array", [("xposed_scope", B.T_ARRAY, SCOPE)])])
    entries, cd, eocd = B.zip_stored([("AndroidManifest.xml", manifest), ("resources.arsc", res),
                                      ("classes.dex", dex),
                                      ("assets/xposed_init", b"com.phm.haptics.Hook\n")])
    key, cert = B.load_key()
    os.makedirs(B.OUT_DIR, exist_ok=True)
    open(OUT, "wb").write(B.v2_sign(entries, cd, eocd, key, cert))
    print(OUT, os.path.getsize(OUT), "dex", len(dex))

if __name__ == "__main__":
    main()
