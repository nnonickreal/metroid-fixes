# Rewrites a QDCM calib json: per-channel shadow curve on the post-blend GC (gamma) LUT.
# Blobs are hex of JSON text with byte pairs swapped (odd length: first byte stays).
#   awk -v s="sR sG sB" -v b=range -f qdcm.awk orig.json > new.json
# s: channel multiplier at black (1 = stock); fades to 1 (cosine) at signal level b (0..1, encoded).
# Modes using the "2p2" curve get Custom 1, modes using Custom 0 (HDR) get Custom 2.
BEGIN {
  for (n = 32; n < 127; n++) { c = sprintf("%c", n); h = sprintf("%02X", n); chr[h] = c; ord[c] = h }
  split(s, S, " "); PI = atan2(0, -1); done = 0
}
function unhex(h,   n, i, t, buf) { # hex -> text, pairs unswapped
  n = length(h) / 2; t = ""; buf = ""
  for (i = 1; i <= n; i++) {
    buf = buf chr[substr(h, 2 * i - 1, 2)]
    if (length(buf) >= 512) { t = t buf; buf = "" }
  }
  return swap(t buf)
}
function swap(x,   n, i, o, buf) {
  n = length(x); o = ""; buf = ""
  i = 1; if (n % 2) { buf = substr(x, 1, 1); i = 2 }
  for (; i < n; i += 2) {
    buf = buf substr(x, i + 1, 1) substr(x, i, 1)
    if (length(buf) >= 512) { o = o buf; buf = "" }
  }
  return o buf
}
function tohex(x,   n, i, o, buf) {
  x = swap(x); n = length(x); o = ""; buf = ""
  for (i = 1; i <= n; i++) {
    buf = buf ord[substr(x, i, 1)]
    if (length(buf) >= 1024) { o = o buf; buf = "" }
  }
  return o buf
}
function field(t, key,   r) {
  if (!match(t, "\"" key "\":\"[^\"]*\"")) { print "ERR no " key > "/dev/stderr"; exit 2 }
  r = substr(t, RSTART + length(key) + 4, RLENGTH - length(key) - 5)
  return r
}
function curve(lst, ch,   v, n, i, x, e, w, m, o) {
  n = split(lst, v, ",")
  if (n < 1280) { print "ERR lut size " n > "/dev/stderr"; exit 2 }
  o = ""
  for (i = 1; i <= 1280; i++) {
    x = (i <= 1024) ? (i - 1) / 1023 : (i - 1025) / 255 * 4 / 1023   # 1024 main + 256 fine (HPM) entries, linear in
    e = (x > 0) ? exp(log(x) / 2.2) : 0                               # as an encoded signal level
    w = (e < b) ? (1 + cos(PI * e / b)) / 2 : 0
    m = 1 + (S[ch] - 1) * w
    x = int(v[i] * m + 0.5); if (x > 1023) x = 1023; if (x < 0) x = 0
    o = o x ","
  }
  return o
}
function lut3(src) { return "{\"lutB\":\"" curve(src[3], 3) "\",\"lutG\":\"" curve(src[2], 2) "\",\"lutR\":\"" curve(src[1], 1) "\"}" }
/"PostBlendGC": "/ {
  match($0, /"PostBlendGC": "[0-9A-F]*"/)
  pre = substr($0, 1, RSTART - 1); post = substr($0, RSTART + RLENGTH)
  t = unhex(substr($0, RSTART + 16, RLENGTH - 17))
  if (t ~ /^\{"Custom":\{"0":\{"lutB"/) {           # Common table
    p = field(t, "2p2"); c0 = substr(t, 1, index(t, "}") )
    A[1] = p; A[2] = p; A[3] = p
    B[1] = field(c0, "lutR"); B[2] = field(c0, "lutG"); B[3] = field(c0, "lutB")
    # keep the rest verbatim (numEntries is a number the parser reads with asUInt: a string aborts the HAL)
    t = c0 ",\"1\":" lut3(A) ",\"2\":" lut3(B) substr(t, length(c0) + 1)
    done++
  } else if (index(t, "\"HPM\":true,\"Predefined\":\"2p2\"")) {
    sub(/"HPM":true,"Predefined":"2p2"/, "\"Custom\":1,\"HPM\":true", t)
  } else if (index(t, "{\"Custom\":0,")) {
    sub(/^\{"Custom":0,/, "{\"Custom\":2,", t)
  }
  print pre "\"PostBlendGC\": \"" tohex(t) "\"" post; next
}
{ print }
END { if (done != 1) { print "ERR common GC table not found" > "/dev/stderr"; exit 2 } }
