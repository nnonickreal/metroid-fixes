package com.phm.haptics;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XC_MethodReplacement;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * Pixel Haptics for Nothing Phone (3): SystemUI, launcher and system_server hooks.
 *
 * Nothing OS keeps the AOSP haptics paths in SystemUI but turns them into no-ops. This module plays
 * them again as composition primitives, rendered by the phmvib HAL shim with Pixel 7 waveforms.
 *
 * What each action plays comes from the WebUI through Settings.Global "phm_haptics":
 *   shade=8:0.5:0,1:0.7:12;shade_g=1.60;shade_s=2.20;slider_step=0.02;...
 * An effect is "primitive:scale:delayMs" items joined by ','; "off" mutes it and "sys" (system
 * actions only) leaves the stock vibration.
 *
 * Android APIs are reached through reflection so the module builds without the Android SDK.
 */
public class Hook implements IXposedHookLoadPackage {
    private static final String TAG = "PHM-Xposed: ";
    private static final int USAGE_TOUCH = 18;
    private static final String KEY = "phm_haptics";
    /** Factory settings = built-in preset "pixel", used until the WebUI saves its own. */
    private static final String DEFAULT_SPEC =
            "shade=8:0.30:0;shade_g=1.65;shade_s=1.50;nav_shade=8:0.54:0,8:0.36:25;nav_shade_g=1.30;nav_shade_s=0.00;"
            + "tile_on=1:0.80:0,1:0.80:70;tile_on_g=2.90;tile_on_s=4.90;tile_off=1:0.80:0,1:0.80:70;tile_off_g=2.90;"
            + "tile_off_s=4.90;slider=7:0.14:0;slider_g=0.95;slider_s=1.80;recents_scroll=2:0.08:0;recents_scroll_g=0.95;"
            + "recents_scroll_s=0.00;long_press=8:0.55:0;long_press_g=1.05;long_press_s=2.00;back_pull=8:0.55:0;"
            + "back_pull_g=0.60;back_pull_s=0.40;back_release=7:0.30:0;back_release_g=1.20;back_release_s=1.00;"
            + "kbd_tap=1:0.30:0;kbd_tap_g=2.20;kbd_tap_s=2.20;kbd_release=1:0.10:0;kbd_release_g=0.90;"
            + "kbd_release_s=0.00;slider_step=0.060;slider_prog=1";
    private static final Map<String, String> DEFAULTS = parse(DEFAULT_SPEC, new HashMap<String, String>());

    /** HapticFeedbackConstants handled in system_server -> action key. */
    private static final Map<Integer, String> FEEDBACK = new HashMap<Integer, String>();
    static {
        FEEDBACK.put(0, "long_press");
        FEEDBACK.put(23, "back_pull");     // GESTURE_THRESHOLD_ACTIVATE
        FEEDBACK.put(24, "back_release");  // GESTURE_THRESHOLD_DEACTIVATE
        FEEDBACK.put(3, "kbd_tap");
        FEEDBACK.put(7, "kbd_release");
    }

    private static Object sApp, sVibrator, sTouchAttrs;
    private static long sLastShadePull, sLastNavShade, sLastScrollTick;

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lp) {
        if ("android".equals(lp.packageName) || "system".equals(lp.packageName)) hookSystemServer(lp.classLoader);
        else if ("com.nothing.launcher".equals(lp.packageName)) hookLauncher(lp.classLoader);
        else if ("com.android.systemui".equals(lp.packageName)) hookSystemUi(lp.classLoader);
    }

    private static void hookSystemUi(ClassLoader cl) {
        // SystemUI also loads a second, unrelated classloader; only the main one has these classes.
        if (find(cl, "com.android.systemui.LauncherProxyService") == null) return;
        XposedBridge.log(TAG + "loading into SystemUI");

        hookAll(cl, "com.android.systemui.scene.ui.viewmodel.SceneContainerHapticsViewModel$playShadePullHaptics$3",
                "emit", 2, new XC_MethodHook() {
                    @Override
                    protected void afterHookedMethod(MethodHookParam p) {
                        if (!(p.args[0] instanceof Boolean)) return;
                        long now = System.currentTimeMillis();
                        if (now - sLastShadePull < 250) return;
                        // The finger that swiped the nav handle down keeps dragging the open shade
                        // and re-crosses the pull threshold.
                        if (now - sLastNavShade < 1200) return;
                        sLastShadePull = now;
                        playAsync("shade", 1f);
                    }
                });

        // Nav handle swipe-down: the launcher calls ISystemUiProxy.expandNotificationPanel and the
        // shade opens programmatically, without crossing the drag threshold above.
        hookAll(cl, "com.android.systemui.LauncherProxyService$1", "expandNotificationPanel", 0,
                new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam p) {
                        long now = System.currentTimeMillis();
                        if (now - sLastShadePull < 250) return;
                        sLastShadePull = now;
                        sLastNavShade = now;
                        playAsync("nav_shade", 1f);
                    }
                });

        XC_MethodHook tileClick = new XC_MethodHook() {
            @Override
            protected void beforeHookedMethod(MethodHookParam p) {
                boolean active = false;
                try {
                    Object st = p.thisObject.getClass().getMethod("getCurrentState").invoke(p.thisObject);
                    active = st != null && (Integer) getField(st, "state") == 2;   // STATE_ACTIVE
                } catch (Throwable t) {
                    logOnce("tile", t);
                }
                playAsync(active ? "tile_off" : "tile_on", 1f);
            }
        };
        hookAll(cl, "com.android.systemui.qs.panels.ui.viewmodel.TileViewModel", "mainClick", 1, tileClick);
        hookAll(cl, "com.android.systemui.qs.panels.ui.viewmodel.TileViewModel", "toggleClick", 0, tileClick);
        hookAll(cl, "com.android.systemui.haptics.msdl.qs.TileHapticsViewModel$onActivated$2",
                "emit", 2, new XC_MethodHook() {
                    @Override
                    protected void beforeHookedMethod(MethodHookParam p) {
                        Object st = p.args[0];
                        if (st == null || !st.getClass().getName().endsWith("TileHapticsState")) return;
                        String s = st.toString();
                        if ("TOGGLE_ON".equals(s)) playAsync("tile_on", 1f);
                        else if ("TOGGLE_OFF".equals(s)) playAsync("tile_off", 1f);
                    }
                });

        String sliderVm = "com.android.systemui.haptics.slider.compose.ui.SliderHapticsViewModel";
        hookAll(cl, sliderVm, "onValueChange", 1, new XC_MethodHook() {
            @Override
            protected void afterHookedMethod(MethodHookParam p) {
                try {
                    final Object vm = p.thisObject;
                    Object type = getField(vm, "currentSliderEventType");
                    if (type == null || !"PROGRESS_CHANGE_BY_USER".equals(type.toString())) {
                        BG.execute(new Runnable() { public void run() { SliderTex.reset(vm); } });
                        return;
                    }
                    final float prog = (Float) normalizeMethod(vm.getClass()).invoke(vm, p.args[0]);
                    BG.execute(new Runnable() { public void run() { SliderTex.onProgress(vm, prog); } });
                } catch (Throwable t) {
                    logOnce("slider", t);
                }
            }
        });
        hookAll(cl, sliderVm, "onValueChangeEnded", 0, new XC_MethodHook() {
            @Override
            protected void afterHookedMethod(MethodHookParam p) {
                final Object vm = p.thisObject;
                BG.execute(new Runnable() { public void run() { SliderTex.reset(vm); } });
            }
        });
        XC_MethodHook texture = new XC_MethodReplacement() {
            @Override
            protected Object replaceHookedMethod(MethodHookParam p) {
                float s = p.args[0] instanceof Float ? (Float) p.args[0] : 0.6f;
                playAsync("slider", Math.max(0.3f, Math.min(1f, s)));
                return null;
            }
        };
        String sliderProvider = "com.android.systemui.haptics.slider.SliderHapticFeedbackProvider";
        hookAll(cl, sliderProvider, "performContinuousSliderDragVibration", 1, texture);
        hookAll(cl, sliderProvider, "performDiscreteSliderDragVibration", 1, texture);
    }

    /** AOSP RecentsView ticks whenever the overview scroll passes a task (lighter when flung fast);
     *  Nothing dropped that override, but PagedView still calls the base method. */
    private static void hookLauncher(ClassLoader cl) {
        final Class<?> recents = find(cl, "com.android.quickstep.views.RecentsView");
        if (recents == null) return;
        XposedBridge.log(TAG + "loading into launcher");
        hookAll(cl, "com.android.launcher3.PagedView", "onScrollOverPageChanged", 0, new XC_MethodHook() {
            @Override
            protected void afterHookedMethod(MethodHookParam p) {
                if (!recents.isInstance(p.thisObject)) return;
                long now = System.currentTimeMillis();
                long gap = now - sLastScrollTick;
                sLastScrollTick = now;
                int minGap = 20;
                try { minGap = Math.max(1, (Integer) getField(p.thisObject, "mScrollHapticMinGapMillis")); }
                catch (Throwable t) { logOnce("scrollgap", t); }
                if (gap < minGap) return;
                playAsync("recents_scroll", Math.max(0.35f, Math.min(1f, gap / (float) (minGap * 6))));
            }
        });
    }

    /** Replaces the VibrationEffect of selected haptic-feedback constants for every app. */
    private static void hookSystemServer(ClassLoader cl) {
        XposedBridge.log(TAG + "loading into system_server");
        XC_MethodHook h = new XC_MethodHook() {
            @Override
            protected void beforeHookedMethod(MethodHookParam p) {
                try {
                    String action = FEEDBACK.get((Integer) p.args[0]);
                    if (action == null) return;
                    Map<String, String> c = config();
                    String spec = c.get(action);
                    if (spec == null || spec.length() == 0 || "sys".equals(spec)) return;
                    if ("off".equals(spec)) { p.setResult(null); return; }
                    String key = action + "|" + spec + "|" + c.get(action + "_g") + "|" + c.get(action + "_s");
                    Object effect = sEffectCache.get(key);
                    if (effect == null) {
                        effect = buildEffect(action, spec, 1f, c);
                        if (effect != null) sEffectCache.put(key, effect);
                    }
                    if (effect != null) p.setResult(effect);
                } catch (Throwable t) {
                    logOnce("feedback", t);
                }
            }
        };
        String provider = "com.android.server.vibrator.HapticFeedbackVibrationProvider";
        hookAll(cl, provider, "getVibration", 2, h);
        hookAll(cl, provider, "getVibrationForInputDevice", 2, h);
    }

    /** Slider texture: one "slider" effect per slider_step of travel, at least 20 ms apart;
     *  slider_prog=1 makes it heavier toward the top of the range. */
    static final class SliderTex {
        private static Object sVm;
        private static float sLast = -1f;
        private static long sLastT;

        static synchronized void reset(Object vm) { if (vm == sVm) sLast = -1f; }

        static synchronized void onProgress(Object vm, float prog) {
            if (vm != sVm || sLast < 0f) { sVm = vm; sLast = prog; return; }
            Map<String, String> c = config();
            float step = parseF(c.get("slider_step"), 0.02f);
            long now = System.currentTimeMillis();
            if (Math.abs(prog - sLast) < step || now - sLastT < 20) return;
            if (prog <= 0.001f || prog >= 0.999f) { sLast = prog; return; }   // Nothing clicks at the ends
            sLast = prog;
            sLastT = now;
            float k = "1".equals(c.get("slider_prog")) ? 0.45f + 0.55f * (float) Math.pow(prog, 1.5) : 1f;
            playAction("slider", k);
        }
    }

    /** vibrate() is a synchronous binder call: it and every Settings read run here, off the main thread. */
    private static final ExecutorService BG = Executors.newSingleThreadExecutor();
    private static final Map<String, Object> sEffectCache = new ConcurrentHashMap<String, Object>();
    private static final Map<Class<?>, Method> sNorm = new ConcurrentHashMap<Class<?>, Method>();
    private static final Map<String, Field> sFields = new ConcurrentHashMap<String, Field>();
    private static volatile Map<String, String> sCfg;
    private static volatile long sCfgT;

    static void playAsync(final String action, final float mult) {
        BG.execute(new Runnable() { public void run() { playAction(action, mult); } });
    }

    static Method normalizeMethod(Class<?> c) throws Exception {
        Method m = sNorm.get(c);
        if (m == null) {
            m = c.getDeclaredMethod("normalize", float.class);
            m.setAccessible(true);
            sNorm.put(c, m);
        }
        return m;
    }

    /** Cached for 1 s, so WebUI changes apply within a second. */
    static Map<String, String> config() {
        long now = System.currentTimeMillis();
        Map<String, String> c = sCfg;
        if (c != null && now - sCfgT < 1000) return c;
        c = readConfig();
        sCfg = c;
        sCfgT = now;
        if (sEffectCache.size() > 64) sEffectCache.clear();
        return c;
    }

    static Map<String, String> readConfig() {
        Map<String, String> m = new HashMap<String, String>(DEFAULTS);
        try {
            Object app = app();
            if (app == null) return m;
            Object cr = app.getClass().getMethod("getContentResolver").invoke(app);
            Class<?> g = Class.forName("android.provider.Settings$Global");
            String v = (String) g.getMethod("getString", Class.forName("android.content.ContentResolver"), String.class)
                    .invoke(null, cr, KEY);
            if (v != null) parse(v, m);
        } catch (Throwable t) {
            logOnce("config", t);
        }
        return m;
    }

    static Map<String, String> parse(String spec, Map<String, String> m) {
        for (String kv : spec.split(";")) {
            int i = kv.indexOf('=');
            if (i > 0) m.put(kv.substring(0, i).trim(), kv.substring(i + 1).trim());
        }
        return m;
    }

    static void playAction(String action, float mult) {
        Map<String, String> c = config();
        String spec = c.get(action);
        if (spec == null || spec.length() == 0 || "off".equals(spec) || "sys".equals(spec)) return;
        try {
            Object effect = buildEffect(action, spec, mult, c);
            if (effect != null) vibrate(effect);
        } catch (Throwable t) {
            logOnce("spec:" + action, t);
        }
    }

    /** Per-action gain and punch go first as NOOP primitives whose delay is a code the phmvib shim
     *  strips (500 + gain*100, 800 + sat*40), followed by the effect items. */
    static Object buildEffect(String action, String spec, float mult, Map<String, String> c) throws Exception {
        Class<?> ve = Class.forName("android.os.VibrationEffect");
        Object comp = ve.getMethod("startComposition").invoke(null);
        Method add = comp.getClass().getMethod("addPrimitive", int.class, float.class, int.class);
        String g = c.get(action + "_g"), s = c.get(action + "_s");
        if (g != null) add.invoke(comp, 0, 1f, 500 + Math.max(0, Math.min(299, Math.round(parseF(g, 1.6f) * 100))));
        if (s != null) add.invoke(comp, 0, 1f, 800 + Math.max(0, Math.min(199, Math.round(parseF(s, 2.2f) * 40))));
        int n = 0;
        for (String it : spec.split(",")) {
            String[] f = it.split(":");
            int prim = Integer.parseInt(f[0].trim());
            if (prim < 1 || prim > 8) continue;
            float sc = Math.max(0f, Math.min(1f, parseF(f.length > 1 ? f[1] : "1", 1f) * mult));
            int d = f.length > 2 ? Math.max(0, Math.min(1000, Integer.parseInt(f[2].trim()))) : 0;
            add.invoke(comp, prim, sc, d);
            n++;
        }
        return n == 0 ? null : comp.getClass().getMethod("compose").invoke(comp);
    }

    static float parseF(String s, float def) {
        try { return s == null ? def : Float.parseFloat(s); } catch (Throwable t) { return def; }
    }

    /** Application context, or the system context in system_server. */
    static Object app() throws Exception {
        if (sApp == null) {
            Class<?> at = Class.forName("android.app.ActivityThread");
            sApp = at.getMethod("currentApplication").invoke(null);
            if (sApp == null) {
                Object thread = at.getMethod("currentActivityThread").invoke(null);
                if (thread != null) sApp = at.getMethod("getSystemContext").invoke(thread);
            }
        }
        return sApp;
    }

    static void vibrate(Object effect) {
        try {
            if (sVibrator == null) {
                Object a = app();
                if (a == null) return;
                sVibrator = a.getClass().getMethod("getSystemService", String.class).invoke(a, "vibrator");
                Class<?> va = Class.forName("android.os.VibrationAttributes");
                sTouchAttrs = va.getMethod("createForUsage", int.class).invoke(null, USAGE_TOUCH);
            }
            Class<?> ve = Class.forName("android.os.VibrationEffect");
            sVibrator.getClass().getMethod("vibrate", ve, Class.forName("android.os.VibrationAttributes"))
                    .invoke(sVibrator, effect, sTouchAttrs);
        } catch (Throwable t) {
            logOnce("play", t);
        }
    }

    private static Class<?> find(ClassLoader cl, String cls) {
        try { return Class.forName(cls, false, cl); } catch (Throwable t) { return null; }
    }

    private static void hookAll(ClassLoader cl, String cls, String name, int argc, XC_MethodHook cb) {
        Class<?> c = find(cl, cls);
        if (c == null) { XposedBridge.log(TAG + "skip " + cls + "." + name + ": class not found"); return; }
        int n = 0;
        for (Method m : c.getDeclaredMethods()) {
            if (m.getName().equals(name) && m.getParameterTypes().length == argc && !m.isBridge()) {
                XposedBridge.hookMethod(m, cb);
                n++;
            }
        }
        XposedBridge.log(TAG + "hooked " + n + "x " + cls.substring(cls.lastIndexOf('.') + 1) + "." + name);
    }

    static Object getField(Object o, String name) throws Exception {
        String key = o.getClass().getName() + "#" + name;
        Field cached = sFields.get(key);
        if (cached != null) return cached.get(o);
        for (Class<?> c = o.getClass(); c != null; c = c.getSuperclass()) {
            try {
                Field f = c.getDeclaredField(name);
                f.setAccessible(true);
                sFields.put(key, f);
                return f.get(o);
            } catch (NoSuchFieldException ignored) {
            }
        }
        throw new NoSuchFieldException(name);
    }

    private static final Set<String> sLogged = new HashSet<String>();
    static synchronized void logOnce(String key, Throwable t) {
        if (sLogged.add(key)) XposedBridge.log(TAG + key + " error: " + t);
    }
}
