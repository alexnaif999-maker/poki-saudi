#!/usr/bin/env bash
# سكربت أوتوماتيكي (Linux / macOS / WSL) لرفع المشروع إلى مستودع GitHub خاص وبناء وتنزيل ملف IPA بدون Mac
# الاستخدام:
#   1) بدون شهادة مدفوعة (يبني ملف IPA جاهز للتثبيت عبر Poki Setup أو SideStore / AltStore / Sideloadly):
#      bash scripts/build-ipa-github.sh poki-saudi-ipa
#   2) مع شهادتك الخاصة (.p12 + .mobileprovision):
#      P12_PASSWORD="كلمة_السر" bash scripts/build-ipa-github.sh poki-saudi-ipa /path/to/cert.p12 /path/to/profile.mobileprovision
set -euo pipefail

REPO_NAME="${1:-poki-saudi-ipa}"
P12_PATH="${2:-}"
PROFILE_PATH="${3:-}"

echo "==> تجهيز مستودع Git خاص ($REPO_NAME) لبناء ملف IPA عبر GitHub Actions..."
if [ ! -d .git ]; then
  git init
  git branch -M main
fi

git add .
git commit -m "Poki 0.5.5 Saudi Edition + GitHub Actions IPA Builder" --allow-empty

if ! gh repo view "$REPO_NAME" >/dev/null 2>&1; then
  gh repo create "$REPO_NAME" --private --source=. --remote=origin
fi

if [ -n "$P12_PATH" ] && [ -n "$PROFILE_PATH" ]; then
  : "${P12_PASSWORD:?يرجى تمرير متغير P12_PASSWORD قبل الأمر}"
  echo "==> رفع شهادتك الخاصة (.p12 + .mobileprovision) بأمان إلى GitHub Secrets..."
  base64 < "$P12_PATH" | tr -d '\r\n' | gh secret set BUILD_CERTIFICATE_BASE64
  base64 < "$PROFILE_PATH" | tr -d '\r\n' | gh secret set BUILD_PROVISION_PROFILE_BASE64
  printf '%s' "$P12_PASSWORD" | gh secret set P12_PASSWORD
  openssl rand -hex 20 | tr -d '\r\n' | gh secret set KEYCHAIN_PASSWORD
  echo "==> تم حفظ أسرار التوقيع بنجاح!"
fi

echo "==> رفع المشروع وتشغيل بناء IPA على خادم macOS السحابي..."
git push -u origin main --force

sleep 6
RUN_ID="$(gh run list --workflow=build-ipa.yml --limit 1 --json databaseId --jq '.[0].databaseId')"
echo "==> متابعة تقدم البناء المباشر (#$RUN_ID)..."
gh run watch "$RUN_ID" --exit-status
mkdir -p ipa-output
gh run download "$RUN_ID" --name Poki-Saudi-IPA --dir ipa-output
echo "==> جاهز! تم تنزيل ملف الـ IPA داخل مجلد ipa-output:"
ls -lh ipa-output
