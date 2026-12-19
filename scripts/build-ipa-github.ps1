# سكربت أوتوماتيكي لمستخدمي Windows (PowerShell) لرفع المشروع إلى GitHub خاص وبناء وتنزيل ملف IPA بدون Mac
# المتطلبات: تثبيت Git و GitHub CLI (gh auth login)
param(
    [string]$RepoName = "poki-saudi-ipa",
    [string]$P12Path = "",
    [string]$P12Password = "",
    [string]$ProfilePath = ""
)

$ErrorActionPreference = "Stop"

Write-Host "==> تجهيز مستودع Git خاص لبناء ملف IPA عبر GitHub Actions..." -ForegroundColor Cyan
if (-not (Test-Path ".git")) {
    git init
    git branch -M main
}

git add .
git commit -m "Poki 0.5.5 Saudi Edition + GitHub Actions IPA Builder" --allow-empty

$repoExists = gh repo view $RepoName 2>$null
if (-not $repoExists) {
    gh repo create $RepoName --private --source=. --remote=origin
}

if ($P12Path -ne "" -and $ProfilePath -ne "") {
    Write-Host "==> تشفير ورفع شهادتك الخاصة (.p12 + .mobileprovision) بأمان إلى GitHub Secrets..." -ForegroundColor Cyan
    $certB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $P12Path)))
    $profB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path $ProfilePath)))
    $kcPass  = [guid]::NewGuid().ToString("N")

    $certB64 | gh secret set BUILD_CERTIFICATE_BASE64
    $profB64 | gh secret set BUILD_PROVISION_PROFILE_BASE64
    $P12Password | gh secret set P12_PASSWORD
    $kcPass | gh secret set KEYCHAIN_PASSWORD
    Write-Host "==> تم حفظ أسرار التوقيع بنجاح (سيتم إنتاج IPA موقّع و IPA غير موقّع)." -ForegroundColor Green
} else {
    Write-Host "==> لم يتم تمرير شهادة .p12 — سيتم بناء Poki-Saudi-0.5.5-unsigned.ipa الجاهز للتثبيت عبر Poki Setup أو AltStore/SideStore." -ForegroundColor Yellow
}

Write-Host "==> رفع الكود وتشغيل بناء IPA على خادم macOS السحابي..." -ForegroundColor Cyan
git push -u origin main --force

Start-Sleep -Seconds 6
$runId = gh run list --workflow=build-ipa.yml --limit 1 --json databaseId --jq ".[0].databaseId"
Write-Host "==> متابعة تقدم البناء المباشر (#$runId)..." -ForegroundColor Cyan
gh run watch $runId --exit-status
mkdir -Force ipa-output | Out-Null
gh run download $runId --name Poki-Saudi-IPA --dir ipa-output
Write-Host "==> تم تنزيل ملف الـ IPA بنجاح داخل مجلد ipa-output!" -ForegroundColor Green
Get-ChildItem ipa-output
