#!/usr/bin/env bash
# =====================================================================
#  daftari-build.sh  —  يبني تطبيق «دفتري» كملف APK
#  الاستخدام:  bash daftari-build.sh [ملف.html] [--no-build]
#  يضع الناتج في:  dist/daftari.apk
# =====================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/android-app"
NO_BUILD=0
SRC=""
for a in "$@"; do
  case "$a" in
    --no-build) NO_BUILD=1 ;;
    *) SRC="$a" ;;
  esac
done

# ---------- 1) إيجاد صفحة التطبيق ----------
if [ -z "$SRC" ]; then
  if [ -f "$ROOT/index.html" ]; then SRC="$ROOT/index.html"
  else SRC="$(ls "$ROOT"/*.html 2>/dev/null | head -n1 || true)"; fi
fi
[ -n "$SRC" ] && [ -f "$SRC" ] || { echo "✗ لم أجد ملف HTML للتطبيق بجانب السكربت"; exit 1; }
ICON="$ROOT/icon-512.png"; [ -f "$ICON" ] || ICON="$ROOT/icon-192.png"
[ -f "$ICON" ] || { echo "✗ لم أجد icon-512.png (شعار التطبيق)"; exit 1; }
echo "• الصفحة: $SRC"
echo "• الشعار: $ICON"

rm -rf "$OUT"
JAVA_DIR="$OUT/app/src/main/java/com/daftari/app"
RES="$OUT/app/src/main/res"
mkdir -p "$JAVA_DIR" "$OUT/app/src/main/assets" \
  "$RES/values" "$RES/values-night" "$RES/drawable" "$RES/drawable-nodpi" \
  "$RES/mipmap-anydpi-v26" "$RES/xml"

# ---------- 2) تجهيز الصفحة (رجوع + جسر أندرويد) ----------
python3 - "$SRC" "$OUT/app/src/main/assets/index.html" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
s = open(src, encoding="utf-8").read()

# (أ) الرجوع من الرئيسية: الضغطة الثانية تخرج من التطبيق فعلًا (داخل WebView لا يكفي history.back)
old = "GT=0;history.back();return}"
assert s.count(old) == 1, "لم أجد منطق الخروج بضغطتين في الصفحة"
s = s.replace(old, "GT=0;if(window.Android&&Android.exitApp){Android.exitApp();return}history.back();return}")

# (ب) جسر: حفظ PDF / مشاركة / طباعة عبر أندرويد + إلغاء اعتماد claude.use على الـ db
shim = r"""<script>
(function(){
 var A=window.Android; if(!A) return;
 function b64(blob){return new Promise(function(ok,no){var r=new FileReader();r.onload=function(){ok(String(r.result).split(',')[1]||'')};r.onerror=no;r.readAsDataURL(blob)})}
 window.claude={use:function(n){
   if(n!=='downloads') return Promise.resolve(null);
   return Promise.resolve({save:function(o){return b64(o.data).then(function(x){
     if(!A.saveFile(o.filename,(o.data&&o.data.type)||'application/pdf',x)) throw new Error('save')})}})
 }};
 try{
  Object.defineProperty(navigator,'share',{configurable:true,value:function(d){d=d||{};
    if(d.files&&d.files.length){var f=d.files[0];
      return b64(f).then(function(x){if(!A.shareFile(f.name,f.type||'application/pdf',x)) throw new Error('share')})}
    A.shareText([d.title,d.text,d.url].filter(Boolean).join('\n'));return Promise.resolve()}});
  Object.defineProperty(navigator,'canShare',{configurable:true,value:function(d){return !!(d&&d.files&&d.files.length)}});
 }catch(e){}
 window.print=function(){A.print()};
})();
</script>
"""
assert "<script>" in s
s = s.replace("<script>", shim + "<script>", 1)
s = s.replace('<link rel="manifest" href="manifest.json">', "")

# (د) حذف «الملاحظة» من الديون (من النموذج ومن معاملات العميل). اسم السلعة في المبيعات يبقى
old_f = """<input id="fItem" placeholder="${o.kind==='sale'?'اسم السلعة':'ملاحظة (اختياري)'}" value="${esc(t.item||'')}">"""
assert s.count(old_f)==1, "لم أجد حقل الملاحظة"
s = s.replace(old_f, """<input id="fItem" ${o.kind==='sale'?'':'type="hidden" '}placeholder="اسم السلعة" value="${esc(t.item||'')}">""")
old_m = """${esc(t.item||'')}${t.item?' · ':''}${t.date}"""
assert s.count(old_m)==1, "لم أجد سطر الملاحظة في المعاملة"
s = s.replace(old_m, """${t.kind==='debt'?'':esc(t.item||'')}${t.kind!=='debt'&&t.item?' · ':''}${t.date}""")

import re
# (ج) نسخ احتياطي كملف / إرسال بالبريد / استرجاع من ملف
BK_JS = r"""const BKN=()=>'daftari-backup-'+today()+'.json';
const bkBlob=()=>new Blob([JSON.stringify(Object.assign({},db,{_img:IMG,_brand:BR}))],{type:'application/json'});
function b64of(b){return new Promise((ok,no)=>{const r=new FileReader();r.onload=()=>ok(String(r.result).split(',')[1]||'');r.onerror=no;r.readAsDataURL(b)})}
async function bkSave(){try{const b=bkBlob();let d=null;
 if(typeof claude!=='undefined'){try{d=await claude.use('downloads')}catch(e){}}
 if(d){await d.save({filename:BKN(),data:b});toast('تم حفظ النسخة الاحتياطية');return}
 const a=document.createElement('a');a.href=URL.createObjectURL(b);a.download=BKN();document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(a.href),5000);toast('تم حفظ النسخة الاحتياطية')
}catch(e){toast('تعذّر حفظ الملف')}}
async function bkMail(){const e=em();if(!e){setTimeout(mailSheet,350);return}
 try{const b=bkBlob(),sub='دفتري: نسخة احتياطية '+today();
  if(window.Android&&Android.emailFile){if(Android.emailFile(BKN(),'application/json',await b64of(b),e,sub,sumBody()))return;throw 0}
  const f=new File([b],BKN(),{type:'application/json'});
  if(navigator.canShare&&navigator.canShare({files:[f]})){try{await navigator.share({files:[f],title:sub,text:sumBody()});return}catch(x){if(x&&x.name==='AbortError')return}}
  await bkSave();openUrl(mailTo(sub,sumBody()+'\n\nأرفق ملف النسخة الاحتياطية المحفوظ في مجلد التنزيلات.'))
 }catch(x){toast('تعذّر إرسال النسخة')}}
let PENDB=null;
function pickBackup(){const i=document.createElement('input');i.type='file';i.accept='.json,application/json,*/*';i.style.display='none';
 i.onchange=async()=>{const f=i.files&&i.files[0];i.remove();if(!f)return;
  try{const o=JSON.parse(await f.text());if(!(o.tx||o.sales))throw 0;PENDB=o;
   sheet(`<h2>استرجاع من ملف</h2><p class="mu">سيستبدل بياناتك الحالية بمحتوى الملف «${esc(f.name)}».</p><div class="two"><button class="btn" data-a="close" style="background:var(--soft);color:var(--ink)">إلغاء</button><button class="btn out2" data-a="rsfok">استرجاع</button></div>`)
  }catch(x){toast('الملف غير صالح كنسخة دفتري')}};
 document.body.appendChild(i);i.click()}
function bkApply(){if(!PENDB)return;const o=PENDB;PENDB=null;
 if(o._img){IMG=o._img;imgSave()}if(o._brand){BR=o._brand;brandSave()}delete o._img;delete o._brand;
 db=migrate(o);save();closeSheet();V={n:'home'};render();toast('تم الاسترجاع')}
"""
anchor = "function restoreSheet(){"
assert s.count(anchor)==1
s = s.replace(anchor, BK_JS + anchor)

old_btns = """${SYNC&&SYNC.ok?'':'<button class="mi" data-a="bk">نسخ احتياطي (نسخ البيانات)</button>'}<button class="mi" data-a="rs">استرجاع</button>"""
assert s.count(old_btns)==1
s = s.replace(old_btns, '<button class="mi" data-a="bkf">💾 حفظ نسخة احتياطية كملف</button><button class="mi" data-a="bkm">✉ إرسال نسخة احتياطية لبريدي</button><button class="mi" data-a="rsf">📂 استرجاع من ملف</button><button class="mi" data-a="rs">استرجاع من نص</button>')

pat = re.compile(r"""\$\{SYNC&&SYNC\.ok\?'':`<a class="mi" target="_blank" rel="noopener" href="\$\{mailTo\('دفتري: نسخة احتياطية '.*?أرسل نسخة احتياطية لبريدي</a>`\}""", re.S)
assert len(pat.findall(s))==1, "لم أجد رابط النسخة بالبريد القديم"
s = pat.sub("", s)

old_act = "bk:backup,rs:restoreSheet,rs2:restore,"
assert s.count(old_act)==1
s = s.replace(old_act, old_act + "bkf:()=>{closeSheet();bkSave()},bkm:()=>{closeSheet();bkMail()},rsf:()=>{closeSheet();pickBackup()},rsfok:bkApply,")

menu_btn = '<button class="ib" data-a="menu" aria-label="المزيد">⋮</button>'
assert s.count(menu_btn)==1
s = s.replace(menu_btn, '<button class="ib" data-a="rsf" aria-label="استرجاع من ملف">📂</button>' + menu_btn)
open(dst, "w", encoding="utf-8").write(s)
print("✓ تم تجهيز الصفحة")
PY

# ---------- 3) الأيقونات والشعار ----------
cp "$ICON" "$RES/drawable-nodpi/logo_full.png"
python3 - "$ICON" "$RES" <<'PY'
import sys
try:
    from PIL import Image, ImageDraw
except ImportError:
    import subprocess
    subprocess.check_call([sys.executable, "-m", "pip", "install", "--quiet", "pillow"])
    from PIL import Image, ImageDraw
icon, res = sys.argv[1], sys.argv[2]
import os
src = Image.open(icon).convert("RGBA")
sizes = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
for d, px in sizes.items():
    os.makedirs(f"{res}/mipmap-{d}", exist_ok=True)
    sq = src.resize((px, px), Image.LANCZOS)
    sq.save(f"{res}/mipmap-{d}/ic_launcher.png")
    # نسخة دائرية للأجهزة القديمة
    big = 4
    rnd = Image.new("RGBA", (px * big, px * big), (0, 0, 0, 0))
    dr = ImageDraw.Draw(rnd); dr.ellipse((0, 0, px * big - 1, px * big - 1), fill=(15, 92, 77, 255))
    inner = int(px * big * 0.84)
    logo = src.resize((inner, inner), Image.LANCZOS)
    o = (px * big - inner) // 2
    rnd.alpha_composite(logo, (o, o))
    rnd.resize((px, px), Image.LANCZOS).save(f"{res}/mipmap-{d}/ic_launcher_round.png")
print("✓ الأيقونات")
PY

cat > "$RES/mipmap-anydpi-v26/ic_launcher.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_background"/>
    <foreground android:drawable="@drawable/ic_launcher_foreground"/>
</adaptive-icon>
EOF
cp "$RES/mipmap-anydpi-v26/ic_launcher.xml" "$RES/mipmap-anydpi-v26/ic_launcher_round.xml"

cat > "$RES/drawable/ic_launcher_background.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <gradient android:angle="315" android:startColor="#1A9078" android:endColor="#0A4538"/>
</shape>
EOF

cat > "$RES/drawable/ic_launcher_foreground.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp" android:height="108dp"
    android:viewportWidth="108" android:viewportHeight="108">
    <group android:scaleX="1.05" android:scaleY="1.05" android:translateX="20.4" android:translateY="20.4">
        <path android:fillColor="#FFFFFF"
            android:pathData="M12 19c7-2.6 14-1.4 20 3 6-4.4 13-5.6 20-3v29c-7-2.6-14-1.4-20 3-6-4.4-13-5.6-20-3z"/>
        <path android:pathData="M32 22v29" android:strokeColor="#0F5C4D" android:strokeAlpha="0.3" android:strokeWidth="1.6"/>
        <path android:pathData="M17 27h9M17 32h9M17 37h6M38 27h9M38 32h6" android:strokeColor="#0F5C4D"
            android:strokeAlpha="0.55" android:strokeWidth="2" android:strokeLineCap="round"/>
        <path android:fillColor="#F2B632" android:pathData="M24 12h8v15l-4-3-4 3z"/>
        <path android:fillColor="#F2B632" android:strokeColor="#FFFFFF" android:strokeWidth="2.4"
            android:pathData="M37 44a9 9 0 1 0 18 0a9 9 0 1 0 -18 0"/>
        <path android:pathData="M46 39.5v9M41.5 44h9" android:strokeColor="#0A4538" android:strokeWidth="2.6" android:strokeLineCap="round"/>
    </group>
</vector>
EOF

# شاشة البداية (الشعار في المنتصف) — أندرويد 12+ وما قبله
cat > "$RES/drawable/splash_icon.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:width="132dp" android:height="132dp" android:gravity="center" android:drawable="@drawable/logo_full"/>
</layer-list>
EOF
cat > "$RES/drawable/splash_bg.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/splash_bg"/>
    <item android:width="150dp" android:height="150dp" android:gravity="center" android:drawable="@drawable/logo_full"/>
</layer-list>
EOF

cat > "$RES/values/colors.xml" <<'EOF'
<resources><color name="splash_bg">#F3F5F4</color></resources>
EOF
cat > "$RES/values-night/colors.xml" <<'EOF'
<resources><color name="splash_bg">#0E1614</color></resources>
EOF
cat > "$RES/values/strings.xml" <<'EOF'
<resources><string name="app_name">دفتري</string></resources>
EOF
cat > "$RES/values/themes.xml" <<'EOF'
<resources>
    <style name="Theme.Daftari" parent="android:Theme.Material.Light.NoActionBar">
        <item name="android:windowBackground">@drawable/splash_bg</item>
        <item name="android:windowSplashScreenBackground">@color/splash_bg</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_icon</item>
    </style>
</resources>
EOF
cat > "$RES/values-night/themes.xml" <<'EOF'
<resources>
    <style name="Theme.Daftari" parent="android:Theme.Material.NoActionBar">
        <item name="android:windowBackground">@drawable/splash_bg</item>
        <item name="android:windowSplashScreenBackground">@color/splash_bg</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/splash_icon</item>
    </style>
</resources>
EOF
cat > "$RES/xml/file_paths.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<paths><cache-path name="shared" path="shared/"/></paths>
EOF

# ---------- 4) المانيفست ----------
cat > "$OUT/app/src/main/AndroidManifest.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET"/>
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>

    <application
        android:label="@string/app_name"
        android:icon="@mipmap/ic_launcher"
        android:roundIcon="@mipmap/ic_launcher_round"
        android:theme="@style/Theme.Daftari"
        android:supportsRtl="true"
        android:allowBackup="true"
        android:enableOnBackInvokedCallback="true"
        android:usesCleartextTraffic="false">

        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:windowSoftInputMode="adjustResize"
            android:configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboard|keyboardHidden|layoutDirection">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>

        <provider
            android:name="androidx.core.content.FileProvider"
            android:authorities="${applicationId}.fileprovider"
            android:exported="false"
            android:grantUriPermissions="true">
            <meta-data android:name="android.support.FILE_PROVIDER_PATHS" android:resource="@xml/file_paths"/>
        </provider>
    </application>
</manifest>
EOF

# ---------- 5) النشاط الرئيسي ----------
cat > "$JAVA_DIR/MainActivity.java" <<'EOF'
package com.daftari.app;

import android.Manifest;
import android.app.Activity;
import android.content.ClipData;
import android.content.ContentValues;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.print.PrintAttributes;
import android.print.PrintManager;
import android.provider.MediaStore;
import android.util.Base64;
import android.webkit.GeolocationPermissions;
import android.webkit.JavascriptInterface;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Toast;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;

import androidx.core.content.FileProvider;
import androidx.webkit.WebViewAssetLoader;

import java.io.File;
import java.io.FileOutputStream;
import java.io.OutputStream;

public class MainActivity extends Activity {
    private static final String HOST = "appassets.androidplatform.net";
    private static final int REQ_FILE = 11, REQ_LOC = 12;

    private WebView web;
    private ValueCallback<Uri[]> fileCb;
    private GeolocationPermissions.Callback geoCb;
    private String geoOrigin;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        boolean night = (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        getWindow().setStatusBarColor(night ? 0xFF0E1614 : 0xFF0F5C4D);

        web = new WebView(this);
        setContentView(web);
        web.setBackgroundColor(Color.TRANSPARENT); // يبقى شعار البداية ظاهرًا حتى تُرسم الصفحة

        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setDatabaseEnabled(true);
        s.setAllowFileAccess(false);
        s.setAllowContentAccess(false);
        s.setGeolocationEnabled(true);
        s.setBuiltInZoomControls(false);
        s.setSupportZoom(false);
        s.setTextZoom(100);

        final WebViewAssetLoader loader = new WebViewAssetLoader.Builder()
                .setDomain(HOST)
                .addPathHandler("/assets/", new WebViewAssetLoader.AssetsPathHandler(this))
                .build();

        web.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView v, WebResourceRequest r) {
                return loader.shouldInterceptRequest(r.getUrl());
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest r) {
                return openExternal(r.getUrl());
            }
        });

        web.setWebChromeClient(new WebChromeClient() {
            @Override
            public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> cb, FileChooserParams p) {
                if (fileCb != null) fileCb.onReceiveValue(null);
                fileCb = cb;
                try {
                    startActivityForResult(p.createIntent(), REQ_FILE);
                } catch (Exception e) {
                    fileCb = null;
                    return false;
                }
                return true;
            }

            @Override
            public void onGeolocationPermissionsShowPrompt(String origin, GeolocationPermissions.Callback cb) {
                if (checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
                    cb.invoke(origin, true, false);
                } else {
                    geoCb = cb;
                    geoOrigin = origin;
                    requestPermissions(new String[]{Manifest.permission.ACCESS_FINE_LOCATION,
                            Manifest.permission.ACCESS_COARSE_LOCATION}, REQ_LOC);
                }
            }
        });

        web.addJavascriptInterface(new Bridge(), "Android");

        // زر الرجوع في الهاتف = نفس زر الرجوع داخل التطبيق (سجل التنقل في الصفحة)
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                    new OnBackInvokedCallback() {
                        @Override
                        public void onBackInvoked() {
                            handleBack();
                        }
                    });
        }

        web.loadUrl("https://" + HOST + "/assets/index.html");
    }

    private void handleBack() {
        if (web != null && web.canGoBack()) web.goBack();
        else finish();
    }

    @Override
    public void onBackPressed() { // أندرويد 12 وما قبله
        handleBack();
    }

    private boolean openExternal(Uri u) {
        String sch = u.getScheme() == null ? "" : u.getScheme();
        if (HOST.equals(u.getHost())) return false;
        if (sch.equals("blob") || sch.equals("data") || sch.equals("about") || sch.equals("javascript")) return false;
        try {
            Intent i = new Intent(sch.equals("tel") ? Intent.ACTION_DIAL : Intent.ACTION_VIEW, u);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            startActivity(i);
        } catch (Exception e) {
            Toast.makeText(this, "لا يوجد تطبيق لفتح هذا الرابط", Toast.LENGTH_SHORT).show();
        }
        return true;
    }

    @Override
    protected void onActivityResult(int req, int res, Intent data) {
        super.onActivityResult(req, res, data);
        if (req == REQ_FILE && fileCb != null) {
            fileCb.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(res, data));
            fileCb = null;
        }
    }

    @Override
    public void onRequestPermissionsResult(int req, String[] perms, int[] results) {
        super.onRequestPermissionsResult(req, perms, results);
        if (req == REQ_LOC && geoCb != null) {
            boolean ok = false;
            for (int r : results) if (r == PackageManager.PERMISSION_GRANTED) ok = true;
            geoCb.invoke(geoOrigin, ok, false);
            geoCb = null;
        }
    }

    @Override
    protected void onDestroy() {
        if (web != null) web.destroy();
        super.onDestroy();
    }

    private static String safeName(String n) {
        String x = (n == null || n.isEmpty()) ? "daftari.pdf" : n;
        return x.replaceAll("[\\\\/:*?\"<>|]+", "-");
    }

    private class Bridge {
        @JavascriptInterface
        public void exitApp() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    finishAffinity();
                }
            });
        }

        @JavascriptInterface
        public boolean saveFile(String name, String mime, String b64) {
            try {
                byte[] d = Base64.decode(b64, Base64.DEFAULT);
                String fn = safeName(name);
                if (Build.VERSION.SDK_INT >= 29) {
                    ContentValues v = new ContentValues();
                    v.put(MediaStore.MediaColumns.DISPLAY_NAME, fn);
                    v.put(MediaStore.MediaColumns.MIME_TYPE, mime);
                    v.put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS);
                    Uri u = getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
                    if (u == null) return false;
                    OutputStream o = getContentResolver().openOutputStream(u);
                    try { o.write(d); } finally { o.close(); }
                } else {
                    File dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS);
                    dir.mkdirs();
                    FileOutputStream o = new FileOutputStream(new File(dir, fn));
                    try { o.write(d); } finally { o.close(); }
                }
                toast("تم الحفظ في مجلد التنزيلات: " + fn);
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        @JavascriptInterface
        public boolean shareFile(String name, String mime, String b64) {
            try {
                byte[] d = Base64.decode(b64, Base64.DEFAULT);
                File dir = new File(getCacheDir(), "shared");
                dir.mkdirs();
                File f = new File(dir, safeName(name));
                FileOutputStream o = new FileOutputStream(f);
                try { o.write(d); } finally { o.close(); }
                Uri u = FileProvider.getUriForFile(MainActivity.this, getPackageName() + ".fileprovider", f);
                final Intent i = new Intent(Intent.ACTION_SEND);
                i.setType(mime);
                i.putExtra(Intent.EXTRA_STREAM, u);
                i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        startActivity(Intent.createChooser(i, "مشاركة"));
                    }
                });
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        @JavascriptInterface
        public boolean emailFile(String name, String mime, String b64, String to, String subject, String body) {
            try {
                byte[] d = Base64.decode(b64, Base64.DEFAULT);
                File dir = new File(getCacheDir(), "shared");
                dir.mkdirs();
                File f = new File(dir, safeName(name));
                FileOutputStream o = new FileOutputStream(f);
                try { o.write(d); } finally { o.close(); }
                Uri u = FileProvider.getUriForFile(MainActivity.this, getPackageName() + ".fileprovider", f);
                final Intent i = new Intent(Intent.ACTION_SEND);
                i.setType(mime);
                i.putExtra(Intent.EXTRA_EMAIL, new String[]{to});
                i.putExtra(Intent.EXTRA_SUBJECT, subject);
                i.putExtra(Intent.EXTRA_TEXT, body);
                i.putExtra(Intent.EXTRA_STREAM, u);
                i.setClipData(ClipData.newRawUri("backup", u));
                i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                runOnUiThread(new Runnable() {
                    @Override
                    public void run() {
                        startActivity(Intent.createChooser(i, "إرسال النسخة الاحتياطية"));
                    }
                });
                return true;
            } catch (Exception e) {
                return false;
            }
        }

        @JavascriptInterface
        public void shareText(String t) {
            final Intent i = new Intent(Intent.ACTION_SEND);
            i.setType("text/plain");
            i.putExtra(Intent.EXTRA_TEXT, t);
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    startActivity(Intent.createChooser(i, "مشاركة"));
                }
            });
        }

        @JavascriptInterface
        public void print() {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    PrintManager pm = (PrintManager) getSystemService(Context.PRINT_SERVICE);
                    pm.print("دفتري", web.createPrintDocumentAdapter("دفتري"), new PrintAttributes.Builder().build());
                }
            });
        }

        private void toast(final String m) {
            runOnUiThread(new Runnable() {
                @Override
                public void run() {
                    Toast.makeText(MainActivity.this, m, Toast.LENGTH_LONG).show();
                }
            });
        }
    }
}
EOF

# ---------- 6) التوقيع (نفس المفتاح في كل بناء ليتحدّث التطبيق فوق القديم دون فقد البيانات) ----------
KS="$ROOT/daftari.keystore"
if [ ! -f "$KS" ]; then
  if command -v keytool >/dev/null 2>&1; then
    keytool -genkeypair -v -keystore "$KS" -alias daftari -keyalg RSA -keysize 2048 -validity 36500 \
      -storepass daftari123 -keypass daftari123 -dname "CN=Daftari, O=Daftari, C=SD" >/dev/null 2>&1
    echo "⚠ أُنشئ مفتاح توقيع جديد: daftari.keystore — ضعه في المستودع (commit) حتى تتحدّث الإصدارات القادمة فوق القديمة"
  else
    echo "⚠ keytool غير موجود، سيتم التوقيع بمفتاح debug"
  fi
fi
if [ -f "$KS" ]; then cp "$KS" "$OUT/app/daftari.keystore"; HAVE_KS=1; else HAVE_KS=0; fi

# ---------- 7) ملفات Gradle ----------
cat > "$OUT/settings.gradle" <<'EOF'
pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories { google(); mavenCentral() }
}
rootProject.name = "Daftari"
include ':app'
EOF
cat > "$OUT/build.gradle" <<'EOF'
plugins { id 'com.android.application' version '8.5.2' apply false }
EOF
cat > "$OUT/gradle.properties" <<'EOF'
android.useAndroidX=true
org.gradle.jvmargs=-Xmx2g -Dfile.encoding=UTF-8
EOF

if [ "$HAVE_KS" = "1" ]; then
  SIGN_CFG="    signingConfigs { daftari { storeFile file('daftari.keystore'); storePassword 'daftari123'; keyAlias 'daftari'; keyPassword 'daftari123' } }"
  SIGN_USE="signingConfig signingConfigs.daftari"
else
  SIGN_CFG=""; SIGN_USE="signingConfig signingConfigs.debug"
fi
cat > "$OUT/app/build.gradle" <<EOF
plugins { id 'com.android.application' }

android {
    namespace 'com.daftari.app'
    compileSdk 34
    defaultConfig {
        applicationId 'com.daftari.app'
        minSdk 24
        targetSdk 34
        versionCode 1
        versionName '1.0'
    }
$SIGN_CFG
    buildTypes {
        release {
            minifyEnabled false
            $SIGN_USE
        }
    }
    compileOptions {
        sourceCompatibility JavaVersion.VERSION_17
        targetCompatibility JavaVersion.VERSION_17
    }
    lint { abortOnError false; checkReleaseBuilds false }
}

tasks.withType(JavaCompile) { options.encoding = 'UTF-8' }

dependencies {
    implementation 'androidx.webkit:webkit:1.10.0'
    implementation 'androidx.core:core:1.12.0'
}
EOF

echo "✓ تم توليد مشروع أندرويد في: $OUT"
if [ "$NO_BUILD" = "1" ]; then echo "(--no-build) يمكنك فتح المجلد android-app في Android Studio"; exit 0; fi

# ---------- 8) البناء ----------
command -v gradle >/dev/null 2>&1 || { echo "✗ gradle غير موجود. على GitHub يتكفّل به build.yml، وعلى جهازك استخدم Android Studio"; exit 1; }
( cd "$OUT" && gradle --no-daemon assembleRelease )
mkdir -p "$ROOT/dist"
cp "$OUT/app/build/outputs/apk/release/app-release.apk" "$ROOT/dist/daftari.apk"
echo "✓ جاهز: dist/daftari.apk"
