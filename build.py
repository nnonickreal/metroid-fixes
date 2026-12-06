#!/usr/bin/env python3
"""Builds the Metroid Fixes KernelSU module = Pixel Haptics (haptics/) + AAC Patcher, Display and the launcher (module/).

  python -I build.py   -> dist/metroid-fixes-<ver>.zip   (run haptics/hal/build_hal.sh first)
"""
import os, re, sys, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "haptics"))
import build as haptics  # noqa: E402

VERSION = "v1.0"
VERSION_CODE = 100
ID = "metroid-fixes"
MOD = os.path.join(HERE, "module")


def src(rel):
    return open(os.path.join(MOD, rel), "rb").read().replace(b"\r\n", b"\n")


def main():
    files = haptics.collect_files()
    for k in list(files):
        if k.endswith((".sh", ".md", ".html", ".js")):
            files[k] = files[k].replace(b"pixel-haptics-metroid", ID.encode())

    page = files.pop("webroot/index.html").decode()
    style = re.search(r"<style>\n(.*?)</style>\n", page, re.S)
    files["webroot/style.css"] = style.group(1).encode()
    page = page.replace(style.group(0), '<link rel="stylesheet" href="style.css">\n')
    head = '<div class="head"><h1>Pixel Haptics</h1>'
    assert head in page
    page = page.replace(head, '<div class="head"><button class="back" onclick="location.href=\'index.html\'">‹</button><h1>Pixel Haptics</h1>')
    files["webroot/haptics.html"] = page.encode()
    for rel in ("webroot/index.html", "webroot/aac.html", "webroot/display.html", "webroot/fx.js", "aac/aacctl.sh",
                "display/displayctl.sh", "display/qdcm.awk"):
        files[rel] = src(rel)
    files["README.md"] = open(os.path.join(HERE, "README.md"), "rb").read().replace(b"\r\n", b"\n")
    files["customize.sh"] = re.sub(rb'- Pixel Haptics for Nothing Phone \(3\) [^\s"]+', ("- Metroid Fixes " + VERSION).encode(), files["customize.sh"])
    for rel in ("customize.sh", "service.sh", "uninstall.sh"):
        for part in ("display", "aac"):  # display first: aac's uninstall wipes /data/adb/metroid-fixes
            files[rel] = files[rel].rstrip(b"\n") + b"\n\n" + src(rel.replace(".sh", "_%s.sh" % part))

    # first, not appended: the haptics part of post-fs-data can exit early
    head, rest = files["post-fs-data.sh"].split(b"\n", 1)
    files["post-fs-data.sh"] = head + b"\n" + src("post-fs-data_display.sh") + b"\n" + rest

    files["module.prop"] = ("id=%s\nname=Metroid Fixes\nversion=%s\nversionCode=%d\nauthor=nnonick\n"
        "description=Fixes for Nothing Phone (3): Pixel Haptics (Pixel 7 haptics engine, per-action tuning, "
        "presets), AAC Patcher (Bluetooth AAC 165 -> 224 kbps, patched on the phone, no system writes) and Display "
        "(white balance, black level and low-brightness green fix via the colour matrix). "
        "Menu in the WebUI.\n" % (ID, VERSION, VERSION_CODE)).encode()

    out_dir = os.path.join(HERE, "dist")
    os.makedirs(out_dir, exist_ok=True)
    out = os.path.join(out_dir, "%s-%s.zip" % (ID, VERSION))
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for n in sorted(files):
            z.writestr(n, files[n])
    print(out, os.path.getsize(out))


if __name__ == "__main__":
    main()
