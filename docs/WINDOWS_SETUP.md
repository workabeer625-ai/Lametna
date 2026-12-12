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

المشروع يتطلب **Flutter 3.44+، Dart 3.12+، Java 17**؛ استخدم أحدث إصدار من قناة **stable** حتى تتطابق أدوات Flutter مع إعداد البناء: **AGP 9.2.1 / Gradle 9.4.1 / Kotlin 2.4.20**. أقل إصدار أندرويد مدعوم الآن **API 24 (Android 7)** بسبب `app_links 7.x`؛ جهاز Motorola edge 5G UW 2021 يعمل بأندرويد أحدث من ذلك.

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
flutter run --dart-define-from-file=env.json
```

إذا ظهر أكثر من جهاز، خذ معرّف جهاز Motorola من `flutter devices` ثم استبدل `DEVICE_ID` في:

```powershell
flutter run -d DEVICE_ID --dart-define-from-file=env.json
```

فعّل **USB debugging** على الهاتف، وقبل رسالة التفويض على الشاشة. إذا كانت النسخة القديمة مثبتة بالفعل وظهرت رسالة توقيع مختلف، احتفظ ببياناتك ثم أزل النسخة القديمة من الهاتف فقط إذا كان هذا مسموحًا لك؛ لا يلزم ذلك عادةً لتشغيل نسخة debug على نفس الجهاز.

### ملف env.json

`env.json` مستثنى من Git. إذا كان لديك ملف سابق احتفظ به. إذا لم يكن موجودًا، أنشئه في جذر المشروع بهذا الشكل (استبدل القيم من مشروع Supabase الخاص بك):

```json
{
  "SUPABASE_URL": "https://YOUR-PROJECT-REF.supabase.co",
  "SUPABASE_ANON_KEY": "YOUR_PUBLIC_ANON_KEY",
  "APP_ENV": "dev"
}
```

لا تضع `service_role` أو أي سر داخل التطبيق. لا ترفع `env.json` إلى Git.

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

أرسل الناتج الكامل لهذه الأوامر، وليس سطر `NullPointerException` وحده:

```powershell
flutter doctor -v
flutter run -v --dart-define-from-file=env.json
```

إذا أردت فحص إعداد إضافة `app_links` مباشرة بعد `flutter pub get`:

```powershell
cd android
.\gradlew.bat :app_links:tasks --stacktrace
cd ..
```

لا تحذف مجلد `.gradle` بالكامل ولا تغيّر إصدارات AGP يدويًا؛ الإصدارات المتوافقة موجودة في المشروع وقالب `tool/android_overrides`.

</div>
