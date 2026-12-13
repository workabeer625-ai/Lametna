<div dir="rtl">

# نقل تعديلات لمّتنا وتشغيل Android على ويندوز

هذه الأوامر مخصصة لـ **PowerShell**. التعديلات موجودة على الفرع `arena/494df235-lametna`؛ لا تحتاج إلى نسخ الملفات يدويًا. لا تستخدم `git reset --hard` حتى لا تفقد تعديلاتك المحلية.

## 1. سحب التعديلات إلى مجلدك الحالي

إذا كان مشروعك موجودًا في `F:\lametna`:

```powershell
cd F:\lametna
git status --short
```

إذا ظهرت تعديلات محلية تريد الاحتفاظ بها، احفظها أولًا (يمكن تخطي هذا السطر إذا كانت النتيجة فارغة):

```powershell
git stash push -u -m "backup-before-lametna-fix"
```

ثم:

```powershell
git fetch origin
```

إذا كان الفرع موجودًا محليًا بالفعل:

```powershell
git switch arena/494df235-lametna
```

وإذا لم يكن موجودًا محليًا (تأكد أن أمر `git fetch` نجح أولًا):

```powershell
git switch -c arena/494df235-lametna --track origin/arena/494df235-lametna
```

بعد ذلك، سواء كان موجودًا أم لا:

```powershell
git pull --ff-only origin arena/494df235-lametna
```

إذا لم يكن لديك نسخة محلية أصلًا، استنسخ الفرع مباشرة إلى مجلد جديد:

```powershell
git clone -b arena/494df235-lametna https://github.com/workabeer625-ai/Lametna.git F:\lametna
cd F:\lametna
```

إذا سبق وحفظت تعديلاتك بـ `stash`، يمكنك الاطلاع عليها عبر `git stash list`. لا تعِد تطبيقها تلقائيًا فوق التعديلات الجديدة؛ إذا احتجتها، استخدم `git stash apply` بعد التأكد أو أرسل لنا أسماء الملفات المتعارضة.

## 2. إعداد Flutter و Android

المشروع يتطلب **Flutter 3.44+، Dart 3.12+، Java 17**؛ يُفضّل أحدث إصدار من قناة **stable**. إعداد البناء مطابق لـ **Flutter 3.50.3**: **AGP 9.3.1 / Gradle 9.5.0 / Kotlin 2.4.20**. أُعلن عن إضافة Android للمكتبات في `settings.gradle.kts` حتى تتمكن إضافات Flutter مثل `app_links` من استخدام `com.android.library` دون تحديد نسخة داخلها. أقل إصدار أندرويد مدعوم الآن **API 24 (Android 7)** بسبب `app_links 7.x`؛ جهاز Motorola edge 5G UW 2021 يعمل بأندرويد أحدث من ذلك.

```powershell
flutter --version
flutter channel stable
flutter upgrade
flutter doctor -v
flutter doctor --android-licenses
```

إذا أظهر `flutter doctor -v` أن Flutter يستخدم Java غير مناسب، ويمكنك العثور على JBR داخل Android Studio:

```powershell
flutter config --jdk-dir "C:\Program Files\Android\Android Studio\jbr"
```

غيّر المسار فقط إذا كان Android Studio مثبّتًا في مكان آخر. ثم:

```powershell
flutter clean
flutter pub get
flutter devices
```

لتشغيل التطبيق، استخدم زر **Debug** في VS Code كما هو موضح أدناه؛ لا تحتاج إلى كتابة أمر `flutter run`. إذا كنت تستخدم هاتفًا حقيقيًا، فعّل **USB debugging** وقبل رسالة التفويض على الشاشة. إذا كانت النسخة القديمة مثبتة بالفعل وظهرت رسالة توقيع مختلف، احتفظ ببياناتك ثم أزل النسخة القديمة من الهاتف فقط إذا كان هذا مسموحًا لك؛ لا يلزم ذلك عادةً لتشغيل نسخة debug على نفس الجهاز.

### ملف env.json

`env.json` مستثنى من Git. إذا كان لديك ملف سابق احتفظ به. إذا لم يكن موجودًا، انسخ `env.example.json` إلى `env.json` في جذر المشروع من Explorer، ثم استبدل القيم من مشروع Supabase الخاص بك:

```json
{
  "SUPABASE_URL": "https://YOUR-PROJECT-REF.supabase.co",
  "SUPABASE_ANON_KEY": "YOUR_PUBLIC_ANON_KEY",
  "APP_ENV": "dev"
}
```

لا تضع `service_role` أو أي سر داخل التطبيق. لا ترفع `env.json` إلى Git. القيم النموذجية أعلاه غير صالحة للتشغيل؛ استبدلها بالقيم العامة من مشروعك في Supabase.

### تشغيل Debug من VS Code (بدون أمر تشغيل)

1. افتح مجلد `F:\lametna` من **File → Open Folder**، بحيث يكون `pubspec.yaml` في جذر المجلد المفتوح. إذا لم يكن موجودًا لديك، انسخ `env.example.json` إلى `env.json` في هذا الجذر، ثم املأ القيم العامة؛ لا تشارك الملف أو المفاتيح.
2. ثبّت/فعّل إضافتي **Dart** و**Flutter** في VS Code إذا لم تكونا مفعّلتين. إذا كنت قد سحبت التعديلات والنافذة مفتوحة، استخدم **Command Palette → Developer: Reload Window** لتحديث إعدادات المشروع.
3. في شريط الحالة أسفل VS Code اختر المحاكي **sdk gphone64 x86 64** (أو أي جهاز تريده). إذا لم يظهر، شغّل المحاكي من Android Studio ثم اختره في VS Code.
4. افتح **Run and Debug** من الشريط الجانبي، واختر **Lametna • Debug (env.json)** من القائمة أعلى اللوحة، ثم اضغط زر التشغيل الأخضر ▶ أو `F5`. يمكن أيضًا استخدام رابط **Debug** فوق `main()` في `lib/main.dart`.
5. إذا كان التطبيق يعمل من جلسة قديمة، اضغط **Stop** (المربع الأحمر) ثم ابدأ Debug من جديد. بعد أي تعديل في `env.json` يلزم إيقاف التطبيق وإعادة Debug؛ **Hot Reload** أو **Hot Restart** لا يعيدان قراءة Dart defines. الإعدادات في `.vscode/launch.json` و`.vscode/settings.json` تمرّر الملف تلقائيًا، ولا تحتاج إلى كتابة أي أمر تشغيل.

إذا ظهرت رسالة «إعدادات الخادم غير مضبوطة»، فتأكد أن الملف باسم `env.json` بالضبط في الجذر، وأنه JSON صالح (ليس تنسيق `.env`)، وأن `SUPABASE_URL` يبدأ بـ `https://` وأن `SUPABASE_ANON_KEY` هو المفتاح العام الفعلي وليس النص النموذجي. إذا ظهر «Could not find file» أو «No such file»، فغالبًا الملف مفقود في مجلد المشروع المفتوح؛ لا تتجاهل الإعداد أو تضع الأسرار داخل `.vscode`.

### إذا ظهر `Failed host lookup` عند إنشاء الحساب

هذه رسالة DNS: التطبيق أرسل طلب التسجيل، لكن الجهاز لم يستطع ترجمة اسم خادم Supabase إلى عنوان IP. وهي تختلف عن «إعدادات الخادم غير مضبوطة»؛ لا تعني أن البريد أو كلمة المرور خاطئة، ولا تثبت أن المشروع محذوف. لا حاجة لإعادة تثبيت Flutter أو Gradle لهذا الخطأ.

1. افتح Chrome **داخل المحاكي** وجرب أي موقع عام. إذا لم يفتح، شغّل/أوقف Wi‑Fi داخل المحاكي وتأكد أن الكمبيوتر متصل. يمكنك أيضًا إغلاق المحاكي ثم اختيار **Cold Boot Now** من **Android Studio → Device Manager** (قائمة `⋮` بجانب المحاكي).
2. إذا كان الإنترنت يعمل داخل المحاكي، افتح لوحة Supabase من متصفح الكمبيوتر وتأكد أن المشروع نشط (وليس متوقفًا/Paused)، ثم قارن **Project URL** في **Project Settings → API** أو **Connect** مع `SUPABASE_URL` في `env.json` حرفًا حرفًا. إذا غيّرت الرابط، أوقف Debug وأعد تشغيله من الزر.
3. افتح في متصفح المحاكي رابط مشروعك من لوحة Supabase وأضف `/auth/v1/health` في نهايته، إن أردت التحقق من خدمة المصادقة تحديدًا. استجابة JSON تعني أن الخدمة وصلت؛ أما فشل DNS في المحاكي مع نجاحه على الكمبيوتر فيشير إلى مشكلة شبكة/DNS أو VPN/Firewall في المحاكي أو الكمبيوتر. إذا فشل أيضًا على الكمبيوتر وكان الرابط مطابقًا للمشروع النشط، تحقق من اتصال الإنترنت/DNS أو حالة Supabase قبل تغيير مفاتيح التطبيق. لا تشارك المفاتيح أو `env.json`.

### إذا توقف VS Code على `AppException(SERVER_ERROR)`

هذا غلاف خطأ عام، وليس سبب الخطأ وحده. في **Run and Debug → BREAKPOINTS** ألغِ تحديد **All Exceptions** إذا كان مفعّلًا، واترك **Uncaught Exceptions** مفعّلًا؛ قد يتوقف VS Code عند خطأ معالج بالفعل إذا كان الخيار الأول مفعّلًا. اضغط **Continue** لمتابعة التطبيق. إذا ظهر التوقف مرة أخرى، انسخ فقط أول 3–5 أسماء ملفات/دوال من **CALL STACK**، وأي رمز آمن يظهر مثل `code=PGRST205` أو `status=503`. لا ترسل محتويات **Variables** أو `env.json` أو أي مفاتيح.

إذا ظهر `SCHEMA_MISSING` أو `PGRST205`/`PGRST202`/`PGRST204`/`42P01`، فغالبًا قاعدة البيانات غير مهيأة أو غير محدثة؛ راجع قسم ترحيلات Supabase أدناه. إذا ظهر `AuthRetryableFetchException` مع `status=5xx`، فتحقق من حالة المشروع وسجلات Auth في لوحة Supabase. لا تغيّر المفاتيح عشوائيًا.

### إذا ظهر الخطأ من `fetchCurrentRound` أو `my_round_status`

`next_round_at` و`paused_at` ودوال `my_active_room` و`my_round_status` و`advance_round` و`pause_game` و`resume_game` تُضاف في `supabase/migrations/20240101000016_gameplay_reliability.sql`. إذا كان مشروع Supabase قديمًا، فالتطبيق الجديد لن يستطيع تحميل الجولة حتى تُطبَّق هذه الترحيلة. من واجهة Supabase: **SQL Editor → New query**، ثم افتح الملف في VS Code وانسخ محتواه كاملًا وألصقه في SQL Editor واضغط **Run**. إذا كانت الترحيلات 0001–0015 غير مطبّقة، طبّقها بالترتيب أولًا؛ لا تعِد تشغيلها إذا كانت موجودة بالفعل. إذا كنت تستخدم Supabase CLI، فالأفضل تطبيقها عبر `supabase db push` بدل النسخ اليدوي؛ راجع القسم 3.

`fetchCurrentRound` يقرأ جدول `rounds` مباشرةً ويطلب `next_round_at`؛ ليس استدعاء RPC. أمّا `fetchMyRoundStatus` فيستدعي `my_round_status`، و`fetchMyActiveRoom` يستدعي `my_active_room` عند فتح الواجهة الرئيسية. يظهر اسم العملية في سجل Debug بصيغة `operation=...`؛ إذا بقي الخطأ، أرسل اسم العملية والرمز فقط دون بيانات حساسة.

للتحقق من وجود الأجزاء المطلوبة فقط، شغّل هذا الاستعلام من SQL Editor:

```sql
select
  exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rounds' and column_name = 'next_round_at') as next_round_at,
  exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'game_sessions' and column_name = 'paused_at') as paused_at,
  to_regprocedure('public.my_active_room()') is not null as my_active_room,
  to_regprocedure('public.my_round_status(uuid)') is not null as my_round_status,
  to_regprocedure('public.advance_round(uuid)') is not null as advance_round,
  to_regprocedure('public.pause_game(uuid)') is not null as pause_game,
  to_regprocedure('public.resume_game(uuid)') is not null as resume_game,
  case when exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'rounds' and column_name = 'next_round_at')
    then has_column_privilege('authenticated', 'public.rounds', 'next_round_at', 'SELECT') else false end as round_column_access,
  coalesce(has_function_privilege('authenticated', to_regprocedure('public.my_active_room()'), 'EXECUTE'), false) as active_room_access,
  coalesce(has_function_privilege('authenticated', to_regprocedure('public.my_round_status(uuid)'), 'EXECUTE'), false) as round_status_access;
```

إذا ظهر `false` لأي جزء، فتأكد من تطبيق الترحيلة 0016 كاملة ومن نجاحها. إذا كانت كل القيم `true` وبقي `PGRST202`/`PGRST204` أو `400`، شغّل `NOTIFY pgrst, 'reload schema';` في SQL Editor لتحديث ذاكرة PostgREST، ثم أعد المحاولة داخل التطبيق أو أعد Debug. لا تغيّر `env.json` لهذا الخطأ.

## 3. تطبيق إصلاح الجولات على Supabase

إصلاح Android وحده لا يغيّر قاعدة البيانات. إذا كان مشروع Supabase موجودًا بالفعل، نفّذ هذه الأوامر من جذر المشروع بعد تثبيت Supabase CLI:

```powershell
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase migration list
supabase db push
supabase functions deploy tick-rounds --no-verify-jwt
```

استبدل `YOUR_PROJECT_REF` بالمعرّف الحقيقي من لوحة Supabase. لا تشارك أي مفتاح سري في المحادثة. إذا كان `CLEANUP_CRON_SECRET` مضبوطًا بالفعل، اتركه كما هو. إذا لم يكن مضبوطًا، عيّنه داخل Supabase ثم استخدم نفس القيمة في جدول `pg_cron` كما هو موضح في [DEPLOYMENT.md](DEPLOYMENT.md#25-الجدولة). دالة `tick-rounds` تتحقق من السر نفسه، وتنتقل بين الجولات حتى لو أغلق الجميع التطبيق.

## 4. إذا بقي خطأ Gradle

إذا ظهر `Timeout waiting to lock build logic queue`، أغلق أي بناء آخر أو مزامنة Gradle في Android Studio/VS Code. إضافة Java في VS Code (`redhat.java`) قد تشغّل عملية Java مستقلة؛ أغلق VS Code تمامًا مؤقتًا إذا كانت هي مالكة القفل، ثم أوقف خدمات Gradle:

```powershell
cd F:\lametna\android
.\gradlew.bat --stop
```

لا توقف عملية Java عشوائية ولا تحذف مجلد `.gradle` بالكامل. إذا بقي القفل، افحص `Owner PID` فقط ثم أوقفه إن تأكدت أنه عملية Gradle قديمة:

```powershell
Get-Process -Id OWNER_PID -ErrorAction SilentlyContinue | Select-Object Id, ProcessName, Path
```

استبدل `OWNER_PID` بالرقم من الخطأ. إذا لم تعد العملية موجودة ولا يوجد بناء نشط، يمكن حذف `android\.gradle\noVersion\buildLogic.lock` وحده ثم إعادة المحاولة.

إذا ظهر `A problem occurred configuring project ':app_links'`، فحص الإضافة مباشرة يعطي سببًا أدق من رسالة Flutter المختصرة:

```powershell
cd F:\lametna
flutter pub get
cd android
.\gradlew.bat :app_links:help --stacktrace
cd ..
```

يمكن أيضًا التحقق من أن ملف بناء الإضافة موجود في مسار Pub Cache الذي يقرأه Flutter:

```powershell
cd F:\lametna
$meta = Get-Content .\.flutter-plugins-dependencies -Raw | ConvertFrom-Json
$plugin = $meta.plugins.android | Where-Object { $_.name -eq 'app_links' }
$plugin | Select-Object name, path
Get-ChildItem -LiteralPath (Join-Path $plugin.path 'android') -Filter 'build.gradle*' | Select-Object Name, Length
```

أرسل نسخة `flutter --version` وقسم `Caused by:` مع أول 15–20 سطرًا بعده، أو رسالة أن ملف البناء مفقود. لا ترسل `env.json` أو سجلًا كاملًا قد يتضمن قيم Dart defines. لا تغيّر إصدارات AGP يدويًا؛ الإصدارات المتوافقة موجودة في المشروع وقالب `tool/android_overrides`.

</div>
