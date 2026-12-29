# =============================================================================
# Hayamimi Live (早耳 Live) ランチャー GUI
# =============================================================================

# --- 1. スクリプトディレクトリ ($ScriptDir) およびリポジトリルート ($ProjectRoot) の高精度動的解決 ---
# Smart App Control (SAC) 対策で [scriptblock]::Create 実行された場合、$PSScriptRoot は NULL になる。
# そのため、コマンドライン引数、カレントディレクトリ、version.txt の実在確認を多段で判定する。
$ScriptDir = $null
$ProjectRoot = $null

# 判定 1: $PSScriptRoot が有効で親に version.txt がある場合 (-File 実行)
if ($PSScriptRoot -and (Test-Path $PSScriptRoot)) {
    $candRoot = Split-Path -Parent $PSScriptRoot
    if (Test-Path (Join-Path $candRoot "version.txt")) {
        $ScriptDir = $PSScriptRoot
        $ProjectRoot = $candRoot
    }
}

# 判定 2: $MyInvocation.MyCommand.Path
if (-not $ProjectRoot -and $MyInvocation.MyCommand.Path -and (Test-Path $MyInvocation.MyCommand.Path)) {
    $candScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $candRoot = Split-Path -Parent $candScriptDir
    if (Test-Path (Join-Path $candRoot "version.txt")) {
        $ScriptDir = $candScriptDir
        $ProjectRoot = $candRoot
    }
}

# 判定 3: コマンドライン文字列からの抽出 (start.bat / start.vbs の ReadAllText 実行時)
if (-not $ProjectRoot) {
    try {
        $cmdLine = [System.Environment]::CommandLine
        if ($cmdLine -match "['""]?([^'""]+?[\\/]scripts[\\/]launcher_gui\.ps1)['""]?") {
            $matchedFile = $matches[1]
            if (Test-Path $matchedFile) {
                $ScriptDir = Split-Path -Parent $matchedFile
                $ProjectRoot = Split-Path -Parent $ScriptDir
            }
        }
    } catch {}
}

# 判定 4: カレントディレクトリがリポジトリルートの場合 (start.bat の cd /d %~dp0 直後)
if (-not $ProjectRoot) {
    $cwd = (Get-Location).Path
    if (Test-Path (Join-Path $cwd "version.txt")) {
        $ProjectRoot = $cwd
        $ScriptDir = Join-Path $cwd "scripts"
    } elseif (Test-Path (Join-Path $cwd "scripts\launcher_gui.ps1")) {
        $ProjectRoot = $cwd
        $ScriptDir = Join-Path $cwd "scripts"
    } elseif ((Split-Path -Leaf $cwd) -eq "scripts" -and (Test-Path (Join-Path (Split-Path -Parent $cwd) "version.txt"))) {
        $ScriptDir = $cwd
        $ProjectRoot = Split-Path -Parent $cwd
    }
}

# 最終フォールバック
if (-not $ProjectRoot) {
    $ProjectRoot = (Get-Location).Path
    $ScriptDir = Join-Path $ProjectRoot "scripts"
}

# --- PowerShell 7 (pwsh.exe) 必須化 & 既存ユーザー自動移行トランポリン ---
# 旧版ランチャー (PS 5.1) からのアップデート直後の再起動や旧 start.vbs からの起動時に、
# PowerShell 7 が未導入であれば公式 MSIX 版を自動導入し、pwsh.exe -File へ透過的に引き継ぐ。
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $pwshExe = $null
    foreach ($cand in @(
        (where.exe pwsh.exe 2>$null | Select-Object -First 1),
        "$env:ProgramFiles\PowerShell\7\pwsh.exe",
        "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe",
        "${env:ProgramFiles(x86)}\PowerShell\7\pwsh.exe"
    )) {
        if ($cand -and (Test-Path -LiteralPath $cand)) { $pwshExe = $cand; break }
    }
    if (-not $pwshExe) {
        $wingetExe = (where.exe winget.exe 2>$null | Select-Object -First 1)
        if (-not $wingetExe -and (Test-Path "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe")) {
            $wingetExe = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"
        }
        if ($wingetExe) {
            Start-Process -FilePath $wingetExe -ArgumentList "install --id Microsoft.PowerShell -e --source winget --accept-package-agreements --accept-source-agreements --silent" -Wait -WindowStyle Hidden
            foreach ($cand in @(
                (where.exe pwsh.exe 2>$null | Select-Object -First 1),
                "$env:ProgramFiles\PowerShell\7\pwsh.exe",
                "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe",
                "${env:ProgramFiles(x86)}\PowerShell\7\pwsh.exe"
            )) {
                if ($cand -and (Test-Path -LiteralPath $cand)) { $pwshExe = $cand; break }
            }
        }
    }
    $selfScript = Join-Path $ScriptDir "launcher_gui.ps1"
    if ($pwshExe -and (Test-Path -LiteralPath $selfScript)) {
        Start-Process -FilePath $pwshExe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$selfScript`""
        exit 0
    }
    Add-Type -AssemblyName PresentationFramework
    [void][System.Windows.MessageBox]::Show(
        "Hayamimi Live の実行には PowerShell 7 (pwsh.exe) が必要です。`r`nMicrosoft Store または https://aka.ms/powershell-release?tag=stable から PowerShell 7 をインストールしてください。",
        "PowerShell 7 が必要です - Hayamimi Live",
        [System.Windows.MessageBoxButton]::OK,
        [System.Windows.MessageBoxImage]::Warning
    )
    exit 1
}

# バージョン番号の解決 (version.txt 優先、フォールバック 2.6.7)
$script:AppVersion = "2.6.7"
$versionTxtFile = Join-Path $ProjectRoot "version.txt"
if (Test-Path $versionTxtFile) {
    try {
        $readVer = (Get-Content -Path $versionTxtFile -Raw -Encoding UTF8).Trim()
        if ($readVer) { $script:AppVersion = $readVer }
    } catch {}
}
$version = "GUI v$script:AppVersion"
$script:VersionCheckUrl = "https://raw.githubusercontent.com/Maximilian2022/hayamimi-live/main/version.txt"

# 既存ユーザーの Git Remote URL 自動更新ヘルパー (ウィンドウ表示後に非同期タイマーから実行)
function Update-GitOriginIfNeeded {
    try {
        if (Test-Path (Join-Path $ProjectRoot ".git")) {
            $currentOrigin = (git -C "$ProjectRoot" remote get-url origin 2>$null)
            if ($currentOrigin -and $currentOrigin -match "Maximilian2022/hayamimi(\.git)?$") {
                git -C "$ProjectRoot" remote set-url origin "https://github.com/Maximilian2022/hayamimi-live.git" 2>$null
                $script:OriginMigrated = "$currentOrigin -> hayamimi-live"
            }
        }
    } catch {}
}

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

# --- スマートアプリコントロール (SAC) 対策: 動的 C# コンパイル (Add-Type -TypeDefinition) を排除 ---
# Add-Type -TypeDefinition は %TEMP% に未署名の一時 .dll を生成するため、Windows 11 の
# スマートアプリコントロール (SAC) によるブロックやクラッシュの原因となる。
# コンソール非表示は start.vbs / start.bat (-WindowStyle Hidden) で担保し、
# プロセス出力ポンプは .NET 標準の ReadLineAsync() で安全に処理する。

<#
.SYNOPSIS
    hayamimi (早耳) - ランチャー GUI (PowerShell 7)
.DESCRIPTION
    WPFを用いたモダンなダークUIランチャー。
    Python 仮想環境または WSL Containers (wslc) を制御して hayamimi を起動・停止し、
    ログ同期、起動完了後のブラウザ自動表示を行います。
#>

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Drawing

# --- WPF ハードウェアアクセラレーション起因の Win32 メッセージクォータ溢れ (エラー 1816) を完全防止 ---
[System.Windows.Media.RenderOptions]::ProcessRenderMode = [System.Windows.Interop.RenderMode]::SoftwareOnly

# --- Windows Defender「コントロールされたフォルダー アクセス」ブロック防止 ---
# OneDrive や保護フォルダー配下での Python バイトコードキャッシュ (__pycache__) 作成を抑止
$env:PYTHONDONTWRITEBYTECODE = "1"
# Python 出力の UTF-8 固定 (Windows CP932 / Shift-JIS 日本語ログ文字化け完全防止)
$env:PYTHONIOENCODING = "utf-8"
$env:PYTHONUTF8 = "1"

# logs フォルダの自動作成
$LogsDir = Join-Path $ProjectRoot "logs"
if (-not (Test-Path $LogsDir)) {
    New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null
}
$LogFile = Join-Path $LogsDir "launcher.log"
# launcher.log が 5MB を超えたら 1 世代だけ退避して肥大化を防ぐ (トラブル時に直近のログを確実に残す)
try {
    if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 5MB)) {
        Move-Item -Path $LogFile -Destination "$LogFile.1" -Force
    }
} catch {}
$ContainerLogFile = Join-Path $LogsDir "container.log"

# 過去のバグで発生した二重ネストフォルダ (scripts/scripts, docs/docs 等) の自動修復
try {
    $nestedCandidateDirs = @("scripts", "docs", "tests", "demo", "mobile", "nginx", ".github")
    foreach ($cand in $nestedCandidateDirs) {
        $pDir = Join-Path $ProjectRoot $cand
        $nDir = Join-Path $pDir $cand
        if ((Test-Path $pDir) -and (Test-Path $nDir) -and (Get-Item $nDir).PSIsContainer) {
            $childItems = Get-ChildItem -Path $nDir
            foreach ($ci in $childItems) {
                $targetCiPath = Join-Path $pDir $ci.Name
                if (-not (Test-Path $targetCiPath)) {
                    Move-Item -Path $ci.FullName -Destination $targetCiPath -Force
                }
            }
            Remove-Item -Path $nDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} catch {}

$ContainerName = "hayamimi_app"
$ImageName = "madpiero/hayamimi:latest"
$MicUrl = "http://localhost:8833/mic"
$ObsUrl = "http://localhost:8833/"
$DashboardUrl = "http://localhost:8833/dashboard"
$ProfileUrl = "http://localhost:8833/profile"

# WPF TextBox メモリ肥大化・描画ハング防止用トリミング設定 (約1,500〜2,000行を維持)
$script:MaxLogTextLength = 80000
$script:TrimTargetLength = 60000

function Trim-LogTextBox {
    if (-not $logTextBox) { return }
    $len = $logTextBox.Text.Length
    if ($len -gt $script:MaxLogTextLength) {
        $cutIdx = $len - $script:TrimTargetLength
        $newlineIdx = $logTextBox.Text.IndexOf("`n", $cutIdx)
        if ($newlineIdx -gt 0 -and $newlineIdx -lt ($len - 100)) {
            $logTextBox.Text = $logTextBox.Text.Substring($newlineIdx + 1)
        } else {
            $logTextBox.Text = $logTextBox.Text.Substring($cutIdx)
        }
    }
}

# ランチャー用ロギング関数 (単一メッセージ)
function Write-AppLog {
    param([string]$Message, [string]$Level = "INFO")
    $now = Get-Date
    $timestamp = $now.ToString("yyyy-MM-dd HH:mm:ss")
    $timeOnly = $now.ToString("HH:mm:ss")
    $logLine = "[$timestamp] [$Level] $Message"

    try {
        [System.IO.File]::AppendAllText($LogFile, "$logLine`r`n", [System.Text.Encoding]::UTF8)
    } catch {}

    if ($logTextBox -and $logScrollViewer) {
        $logTextBox.AppendText("[$timeOnly] $Message`r`n")
        Trim-LogTextBox
        $logScrollViewer.ScrollToEnd()
    }
}

# ランチャー用ロギング関数 (複数行バッチ・メッセージキュー溢れ防止)
function Write-AppLogBatch {
    param([System.Collections.IEnumerable]$Messages, [string]$Level = "INFO")
    if (-not $Messages) { return }
    $now = Get-Date
    $timestamp = $now.ToString("yyyy-MM-dd HH:mm:ss")
    $timeOnly = $now.ToString("HH:mm:ss")

    $fileSb = [System.Text.StringBuilder]::new()
    $guiSb = [System.Text.StringBuilder]::new()
    $count = 0

    foreach ($msg in $Messages) {
        if (-not $msg) { continue }
        [void]$fileSb.AppendLine("[$timestamp] [$Level] $msg")
        [void]$guiSb.AppendLine("[$timeOnly] $msg")
        $count++
    }
    if ($count -eq 0) { return }

    try {
        [System.IO.File]::AppendAllText($LogFile, $fileSb.ToString(), [System.Text.Encoding]::UTF8)
    } catch {}

    if ($logTextBox -and $logScrollViewer) {
        $logTextBox.AppendText($guiSb.ToString())
        Trim-LogTextBox
        $logScrollViewer.ScrollToEnd()
    }
}

# --- トラブルシュート用ヘルパー ---
$script:UpdateStateFile = Join-Path (Join-Path $ProjectRoot "config") "update_state.txt"
$script:ContainerStampFile = Join-Path (Join-Path $ProjectRoot "config") "container_image_stamp.json"
$script:WslcBannerAction = "InstallWslc"
$script:PendingBuildFingerprint = $null

# git を実行し、標準出力・標準エラー・終了コードを返す
function Invoke-GitCapture {
    param([string[]]$GitArgs)
    $r = [pscustomobject]@{ Out = ""; Err = ""; Code = -1; Error = $null }
    try {
        $p = [System.Diagnostics.ProcessStartInfo]::new()
        $p.FileName = "git.exe"
        $p.Arguments = (@("-C", "`"$ProjectRoot`"") + $GitArgs) -join " "
        $p.RedirectStandardOutput = $true
        $p.RedirectStandardError = $true
        $p.UseShellExecute = $false
        $p.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($p)
        $r.Out = $proc.StandardOutput.ReadToEnd().Trim()
        $r.Err = $proc.StandardError.ReadToEnd().Trim()
        $proc.WaitForExit()
        $r.Code = $proc.ExitCode
    } catch {
        $r.Error = $_.Exception.Message
    }
    return $r
}

# ローカル version.txt を読み直す (メモリ上の AppVersion ではなくディスクの実値)
function Get-LocalVersionFromDisk {
    $f = Join-Path $ProjectRoot "version.txt"
    if (-not (Test-Path $f)) { return $null }
    try {
        $raw = (Get-Content -Path $f -Raw -Encoding UTF8).Trim()
        return $raw
    } catch {
        Write-AppLog "[更新診断] version.txt の読み取りに失敗: $($_.Exception.Message)" "WARN"
        return $null
    }
}

# 更新に失敗したバージョンの記録 (起動時の自動ダイアログ繰り返し防止)
function Get-UpdateFailedVersion {
    try {
        if (Test-Path $script:UpdateStateFile) {
            return (Get-Content -Path $script:UpdateStateFile -Raw -Encoding UTF8).Trim()
        }
    } catch {}
    return $null
}
function Set-UpdateFailedVersion {
    param([string]$Version)
    try {
        $dir = Split-Path -Parent $script:UpdateStateFile
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ($Version) {
            [System.IO.File]::WriteAllText($script:UpdateStateFile, $Version, [System.Text.Encoding]::UTF8)
        } elseif (Test-Path $script:UpdateStateFile) {
            Remove-Item -Path $script:UpdateStateFile -Force -ErrorAction SilentlyContinue
        }
    } catch {
        Write-AppLog "[更新診断] 更新状態ファイルの書き込みに失敗: $($_.Exception.Message)" "WARN"
    }
}

# Smart App Control (SAC) 状態取得 (0:オフ, 1:オン(強制), 2:評価モード, -1:取得不可)
function Get-SmartAppControlState {
    try {
        $prop = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy" -Name VerifiedAndReputablePolicyState -ErrorAction Stop
        return [int]$prop.VerifiedAndReputablePolicyState
    } catch {
        return -1
    }
}

function Test-IsSmartAppControlActive {
    $st = Get-SmartAppControlState
    return ($st -eq 1 -or $st -eq 2)
}

function Test-IsTrustedSignedExecutable {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or -not (Test-Path -LiteralPath $FilePath)) {
        return $false
    }
    try {
        $item = Get-Item -LiteralPath $FilePath -ErrorAction Stop
        if ($item.Length -le 0) { return $false }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
        $sig = Get-AuthenticodeSignature -LiteralPath $FilePath -ErrorAction Stop
        return ($sig.Status -eq [System.Management.Automation.SignatureStatus]::Valid)
    } catch {
        return $false
    }
}

# 起動時の環境診断 (ログに残してサポート時に原因を追えるようにする)
function Write-EnvDiagnostics {
    try {
        Write-AppLog "========== 環境診断 =========="
        Write-AppLog "[診断] launcher v$script:AppVersion / PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)) / OS $([System.Environment]::OSVersion.Version)"
        Write-AppLog "[診断] ProjectRoot=$ProjectRoot / ScriptDir=$ScriptDir / CWD=$((Get-Location).Path)"
        Write-AppLog "[診断] LanguageMode=$($ExecutionContext.SessionState.LanguageMode) (ConstrainedLanguage の場合は SAC/AppLocker の制限下)"
        $sac = Get-SmartAppControlState
        if ($sac -ge 0) {
            $sacText = switch ($sac) { 0 { "オフ" } 1 { "オン (強制)" } 2 { "評価モード" } default { "不明($sac)" } }
            Write-AppLog "[診断] スマートアプリコントロール: $sacText"
        } else {
            Write-AppLog "[診断] スマートアプリコントロール状態は取得できませんでした"
        }
        $verFile = Get-LocalVersionFromDisk
        Write-AppLog "[診断] version.txt(ディスク)='$verFile' / 起動時に読んだ版='$script:AppVersion'"
        $failedVer = Get-UpdateFailedVersion
        if ($failedVer) { Write-AppLog "[診断] 前回更新に失敗した版: v$failedVer (起動時の自動ダイアログは抑止)" "WARN" }
        if ($script:OriginMigrated) { Write-AppLog "[診断] git origin を付け替えました: $script:OriginMigrated" }

        $gitPath = (Get-Command git.exe -ErrorAction SilentlyContinue).Source
        if ($gitPath) {
            Write-AppLog "[診断] git: $gitPath"
            if (Test-Path (Join-Path $ProjectRoot ".git")) {
                $o = Invoke-GitCapture @("remote", "get-url", "origin")
                $h = Invoke-GitCapture @("rev-parse", "--short", "HEAD")
                $s = Invoke-GitCapture @("status", "--porcelain")
                $dirtyCount = if ($s.Out) { @($s.Out -split "`r?`n").Count } else { 0 }
                Write-AppLog "[診断] git origin=$($o.Out) / HEAD=$($h.Out) / 未コミット変更=${dirtyCount}件"
            } else {
                Write-AppLog "[診断] .git なし (ZIP 配布の環境。更新は ZIP 取得で行われます)"
            }
        } else {
            Write-AppLog "[診断] git が見つかりません (更新は ZIP 取得で行われます)" "WARN"
        }
        foreach ($rel in @("scripts\realtime_transcribe.py", ".venv\Scripts\python.exe", ".venv_gpu\Scripts\python.exe", "tools\uv\uv.exe")) {
            $fp = Join-Path $ProjectRoot $rel
            if (Test-Path -LiteralPath $fp) {
                $zone = Get-Item -LiteralPath $fp -Stream Zone.Identifier -ErrorAction SilentlyContinue
                $mark = if ($zone) { "MOTWあり(ブロックされる可能性)" } else { "MOTWなし" }
                $sigInfo = ""
                if ($rel.EndsWith(".exe")) {
                    $sigText = "未署名/取得不可"
                    try {
                        $sig = Get-AuthenticodeSignature -LiteralPath $fp -ErrorAction Stop
                        $subj = if ($sig.SignerCertificate -and $sig.SignerCertificate.Subject) {
                            ($sig.SignerCertificate.Subject -split ',')[0]
                        } else { "" }
                        $sigText = if ($subj) { "$($sig.Status) ($subj)" } else { "$($sig.Status)" }
                    } catch {}
                    $sigInfo = " / 署名: $sigText"
                }
                Write-AppLog "[診断] $rel : $mark$sigInfo"
            }
        }
        foreach ($m in (Get-ModelPinStates)) {
            $pinShort = $m.Pin.Substring(0, [Math]::Min(7, $m.Pin.Length))
            $instShort = if ($m.Installed) { $m.Installed.Substring(0, [Math]::Min(7, $m.Installed.Length)) } else { "-" }
            $lvl = if ($m.State -eq "stale") { "WARN" } else { "INFO" }
            Write-AppLog "[診断] モデル $($m.Key): 固定=$pinShort / 導入=$instShort / 状態=$($m.State)" $lvl
        }
        Write-AppLog "[診断] ログファイル: $LogFile"
    } catch {
        Write-AppLog "[診断] 環境診断中に例外: $($_.Exception.Message)" "WARN"
    }
}

# --- スマートアプリコントロール (SAC) & Mark of the Web (Zone.Identifier) 自動解除ヘルパー ---
function Unblock-ProjectFiles {
    param([string]$RootDir = $ProjectRoot)
    try {
        if (-not $RootDir -or -not (Test-Path $RootDir)) { return }
        # ルート直下および主要サブフォルダのうち Zone.Identifier ストリームを持つファイルのみに絞って解除 (I/O 削減・高速化)
        Get-ChildItem -LiteralPath $RootDir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @(".ps1", ".bat", ".vbs", ".py", ".cmd") } |
            ForEach-Object {
                $uf = $_.FullName
                if (Get-Item -LiteralPath $uf -Stream Zone.Identifier -ErrorAction SilentlyContinue) {
                    try { Unblock-File -LiteralPath $uf -ErrorAction Stop } catch { Write-AppLog "[Unblock] 失敗: $uf : $($_.Exception.Message)" "WARN" }
                }
            }

        $subDirs = @(
            (Join-Path $RootDir "scripts"),
            (Join-Path $RootDir "tools"),
            (Join-Path $RootDir ".venv\Scripts"),
            (Join-Path $RootDir ".venv_gpu\Scripts")
        )
        foreach ($d in $subDirs) {
            if (Test-Path $d) {
                Get-ChildItem -LiteralPath $d -Recurse -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.Extension -in @(".ps1", ".bat", ".vbs", ".py", ".exe", ".dll", ".pyd") } |
                    ForEach-Object {
                        $uf = $_.FullName
                        if (Get-Item -LiteralPath $uf -Stream Zone.Identifier -ErrorAction SilentlyContinue) {
                            try { Unblock-File -LiteralPath $uf -ErrorAction Stop } catch { Write-AppLog "[Unblock] 失敗: $uf : $($_.Exception.Message)" "WARN" }
                        }
                    }
            }
        }
    } catch {}
}

$script:UvBlockedBySac = $false

# スマートアプリコントロール (SAC) でブロックされない安全な uv 実行可能ファイルの検証・取得関数
function Get-SafeUvCommand {
    if ($script:UvBlockedBySac) { return $null }
    $cand = $null
    try {
        $sysUv = (where.exe uv 2>$null | Select-Object -First 1)
        if ($sysUv -and (Test-Path $sysUv)) {
            $cand = $sysUv
        } else {
            $localUv = Join-Path $ProjectRoot "tools\uv\uv.exe"
            if (Test-Path $localUv) {
                $cand = $localUv
            }
        }
    } catch {}

    if (-not $cand) { return $null }

    # SAC 有効環境では未署名 uv.exe を起動する前に署名確認を行い、ブロック警告ダイアログ自体を抑止する
    if ((Test-IsSmartAppControlActive) -and -not (Test-IsTrustedSignedExecutable -FilePath $cand)) {
        $script:UvBlockedBySac = $true
        Write-AppLog "Smart App Control 有効環境で未署名の uv.exe を検出したため使用をスキップし、公式 Python (pip) を使用します: $cand" "WARN"
        $localUv = Join-Path $ProjectRoot "tools\uv\uv.exe"
        if ($cand -eq $localUv -and (Test-Path $localUv)) {
            try { Move-Item -LiteralPath $localUv -Destination "$localUv.blocked" -Force -ErrorAction SilentlyContinue } catch {}
        }
        return $null
    }

    try {
        Unblock-File -LiteralPath $cand -ErrorAction SilentlyContinue
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $cand
        $pinfo.Arguments = "--version"
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $proc.WaitForExit(2000) | Out-Null
        if ($proc.ExitCode -eq 0) {
            return $cand
        }
    } catch {
        # スマートアプリコントロール (SAC) 等による起動ブロックを検知した場合
        $script:UvBlockedBySac = $true
        Write-AppLog "スマートアプリコントロール等のセキュリティポリシーにより uv.exe が制限されているため、公式 Python (pip) に自動フォールバックします。" "WARN"
        # 次回以降 SAC のブロックポップアップが出ないようローカルの未署名 uv.exe をリネーム隔離
        $localUv = Join-Path $ProjectRoot "tools\uv\uv.exe"
        if (Test-Path $localUv) {
            try { Move-Item -LiteralPath $localUv -Destination "$localUv.blocked" -Force -ErrorAction SilentlyContinue } catch {}
        }
        return $null
    }
    return $null
}

# UI メッセージループ維持 & 外部プロセス非同期逐次ロギング待機関数 (Add-Type不要 / パイプ詰まりデッドロック完全根絶)
function Wait-ProcessWithUiPump {
    param(
        [System.Diagnostics.Process]$Proc,
        [string]$LogPrefix = "[処理中]"
    )
    if (-not $Proc) { return }

    $outTask = $null
    $errTask = $null
    try { $outTask = $Proc.StandardOutput.ReadLineAsync() } catch {}
    try { $errTask = $Proc.StandardError.ReadLineAsync() } catch {}

    while (($null -ne $outTask) -or ($null -ne $errTask) -or (-not $Proc.HasExited)) {
        # WPF UI メッセージループを明示的に実行し、OSからの「応答なし」判定を根絶
        try {
            [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
        } catch {}

        # 標準出力の非ブロッキング逐次読み取り
        while (($null -ne $outTask) -and $outTask.IsCompleted) {
            $line = $null
            try { $line = $outTask.GetAwaiter().GetResult() } catch { $line = $null }
            if ($null -ne $line) {
                if ($line.Trim()) {
                    Write-AppLog "$LogPrefix $($line.Trim())" "INFO"
                }
                try { $outTask = $Proc.StandardOutput.ReadLineAsync() } catch { $outTask = $null }
            } else {
                $outTask = $null
            }
        }

        # 標準エラーの非ブロッキング逐次読み取り
        while (($null -ne $errTask) -and $errTask.IsCompleted) {
            $errLine = $null
            try { $errLine = $errTask.GetAwaiter().GetResult() } catch { $errLine = $null }
            if ($null -ne $errLine) {
                if ($errLine.Trim()) {
                    Write-AppLog "$LogPrefix $($errLine.Trim())" "INFO"
                }
                try { $errTask = $Proc.StandardError.ReadLineAsync() } catch { $errTask = $null }
            } else {
                $errTask = $null
            }
        }

        if (($null -ne $outTask) -or ($null -ne $errTask) -or (-not $Proc.HasExited)) {
            Start-Sleep -Milliseconds 40
        }
    }
    try { $Proc.WaitForExit(1000) | Out-Null } catch {}
}

# --- 高精度クラウド同期検出 (レジストリ / Cloud Filter 属性 / パス名非依存) ---
function Test-CloudSyncPath {
    param([string]$Path)
    try {
        if (-not $Path) { return $false }

        # 1. Windows レジストリに登録された全 OneDrive 同期ルート (個人/学校/法人)
        $odRoots = Get-ChildItem "HKCU:\Software\Microsoft\OneDrive\Accounts" -ErrorAction SilentlyContinue |
            ForEach-Object { (Get-ItemProperty $_.PSPath).UserFolder } |
            Where-Object { $_ -and (Test-Path $_) }

        foreach ($r in $odRoots) {
            if ($Path.StartsWith($r, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }

        # 2. 環境変数 (OneDrive, OneDriveConsumer, OneDriveCommercial)
        $envRoots = @($env:OneDrive, $env:OneDriveConsumer, $env:OneDriveCommercial) | Where-Object { $_ -and (Test-Path $_) }
        foreach ($er in $envRoots) {
            if ($Path.StartsWith($er, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }

        # 3. リダイレクトされた User Shell Folders (Documents, Desktop)
        $shellFolders = Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -ErrorAction SilentlyContinue
        if ($shellFolders) {
            $specialPaths = @($shellFolders.Personal, $shellFolders.Desktop) | Where-Object { $_ -and (Test-Path $_) }
            foreach ($sp in $specialPaths) {
                if ($Path.StartsWith($sp, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $item = Get-Item $sp -Force -ErrorAction SilentlyContinue
                    if ($item -and ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                        return $true
                    }
                }
            }
        }

        # 4. パス文字列フォールバック
        if ($Path -match "(?i)OneDrive|Dropbox|Google Drive|iCloudDrive") {
            return $true
        }
    } catch {}
    return $false
}

# --- 案1: OneDrive モデル・仮想環境永続ピン留め保護 (+p -u: 完全ポータブル) ---
$script:IsRepairingVenv = $false

function Protect-OneDriveDirectory {
    param(
        [string]$TargetDir,
        [string]$Label = ""
    )
    try {
        if (-not $TargetDir -or -not (Test-Path $TargetDir)) { return $false }
        if (Test-CloudSyncPath $ProjectRoot) {
            $null = cmd.exe /c "attrib.exe +p -u `"$TargetDir`" /s /d" 2>&1
            if ($Label) {
                Write-AppLog "✔ OneDrive クラウド保護: $Label をローカル永続保持に設定しました (attrib +p -u)" "INFO"
            }
            return $true
        }
    } catch {
        Write-AppLog "モデル・仮想環境保護属性の適用中に警告が発生しました ($Label): $_" "WARN"
    }
    return $false
}

function Protect-ModelFiles {
    <#
    .SYNOPSIS
        OneDrive のファイルオンデマンドによるモデル消失 (0バイトスタブ化) を防ぐため、
        models フォルダに「常にこのデバイスに保持する (+p -u)」属性を付与します。
    #>
    $modelsDir = Join-Path $ProjectRoot "models"
    Protect-OneDriveDirectory -TargetDir $modelsDir -Label "models フォルダ" | Out-Null
}

function Protect-VenvFiles {
    param([switch]$IncludeGpu)
    $venvDir = Join-Path $ProjectRoot ".venv"
    if (Test-Path $venvDir) {
        Protect-OneDriveDirectory -TargetDir $venvDir -Label ".venv フォルダ" | Out-Null
    }
    if ($IncludeGpu) {
        $gpuVenvDir = Join-Path $ProjectRoot ".venv_gpu"
        if (Test-Path $gpuVenvDir) {
            Protect-OneDriveDirectory -TargetDir $gpuVenvDir -Label ".venv_gpu フォルダ" | Out-Null
        }
    }
}

# scripts/model_pins.json の固定版と、models/<dest>/.hayamimi_revision の記録を比べる
# State: current (一致) / legacy (固定前の導入だが同一内容) / stale (版が違う → 取り直し) / missing
function Get-ModelPinStates {
    $result = @()
    try {
        $pinsFile = Join-Path $ProjectRoot "scripts\model_pins.json"
        if (-not (Test-Path $pinsFile)) { return $result }
        $pins = (Get-Content -Path $pinsFile -Raw -Encoding UTF8 | ConvertFrom-Json).models
        foreach ($prop in $pins.PSObject.Properties) {
            $p = $prop.Value
            $installed = $null
            $state = "cache"
            if ($p.dest) {
                $dir = Join-Path $ProjectRoot ("models\" + $p.dest)
                $markerFile = Join-Path $dir ".hayamimi_revision"
                if (Test-Path $markerFile) {
                    try { $installed = (Get-Content -Path $markerFile -Raw -Encoding UTF8).Trim() } catch {}
                }
                if (-not (Test-Path $dir)) { $state = "missing" }
                elseif ($installed -eq $p.revision) { $state = "current" }
                elseif ((-not $installed) -and $p.legacy_ok) { $state = "legacy" }
                else { $state = "stale" }
            }
            $result += [pscustomobject]@{ Key = $prop.Name; Repo = $p.repo; Pin = $p.revision; Installed = $installed; State = $state }
        }
    } catch {
        Write-AppLog "[モデル版] model_pins.json の読み取りに失敗: $($_.Exception.Message)" "WARN"
    }
    return $result
}

# 起動時の自己修復 (--minimal --translators --punct-4class) で取り直せるモデル
$script:SelfHealPinKeys = @("mojicast-punct-onnx", "punct-ja-4class", "fugumt-ja-en", "small100")

function Test-ModelsReady {
    $stale = @(Get-ModelPinStates | Where-Object { $_.State -eq "stale" -and $_.Key -in $script:SelfHealPinKeys })
    if ($stale.Count -gt 0) {
        foreach ($s in $stale) {
            $inst = if ($s.Installed) { $s.Installed.Substring(0, [Math]::Min(7, $s.Installed.Length)) } else { "不明" }
            Write-AppLog "[モデル版] $($s.Key) を更新します: $inst → $($s.Pin.Substring(0, 7))" "INFO"
        }
        return $false
    }
    $modelsDir = Join-Path $ProjectRoot "models"
    $coreRzKey = Join-Path $modelsDir "sherpa-onnx-zipformer-ja-en-reazonspeech-2025-01-17\tokens.txt"
    $coreLidKey = Join-Path $modelsDir "sherpa-onnx-whisper-tiny\tiny-tokens.txt"
    $vadKey = Join-Path $modelsDir "silero_vad.onnx"
    $fuguKey = Join-Path $modelsDir "mojicast-fugumt-ja-en-ct2\source.spm"
    $m2mKey = Join-Path $modelsDir "small100-ct2-int8\model.bin"
    $punct4Key = Join-Path $modelsDir "punct-ja-4class-permissive\punct_4class.onnx"
    return (Test-Path $coreRzKey) -and ((Get-Item $coreRzKey -Force).Length -gt 0) -and `
           (Test-Path $coreLidKey) -and ((Get-Item $coreLidKey -Force).Length -gt 0) -and `
           (Test-Path $vadKey) -and ((Get-Item $vadKey -Force).Length -ge 2000000) -and `
           (Test-Path $fuguKey) -and ((Get-Item $fuguKey -Force).Length -gt 0) -and `
           (Test-Path $m2mKey) -and ((Get-Item $m2mKey -Force).Length -gt 0) -and `
           (Test-Path $punct4Key) -and ((Get-Item $punct4Key -Force).Length -gt 0)
}

function Ensure-HaasJaModel {
    param(
        [string]$VenvPython,
        [string]$Folder,
        [long]$MinDataBytes,
        [string]$Flag,
        [string]$SizeLabel
    )
    $modelDir = Join-Path $ProjectRoot ("models\" + $Folder)
    $dataFile = Join-Path $modelDir "encoder.onnx.data"
    $markerFile = Join-Path $modelDir ".hayamimi_revision"

    $expectedRev = $null
    try {
        $pinsFile = Join-Path $ProjectRoot "scripts\model_pins.json"
        if (Test-Path $pinsFile) {
            $expectedRev = (Get-Content -Path $pinsFile -Raw -Encoding UTF8 | ConvertFrom-Json).models.'haas-ja-onnx'.revision
        }
    } catch {}

    $currentRev = $null
    if (Test-Path $markerFile) {
        try { $currentRev = (Get-Content -Path $markerFile -Raw -Encoding UTF8).Trim() } catch {}
    }

    $requiredFiles = @("encoder.onnx", "encoder.onnx.data", "decoder_joint.onnx", "decoder_joint.onnx.data", "tokenizer.model")
    $hasAllFiles = $true
    foreach ($reqName in $requiredFiles) {
        $reqItem = Get-Item (Join-Path $modelDir $reqName) -ErrorAction SilentlyContinue
        if (-not $reqItem -or $reqItem.Length -le 0) {
            $hasAllFiles = $false
            break
        }
    }
    $dataItem = Get-Item $dataFile -ErrorAction SilentlyContinue
    $needsDownload = (-not $hasAllFiles) -or (-not $dataItem) -or ($dataItem.Length -lt $MinDataBytes) -or ($expectedRev -and ($currentRev -ne $expectedRev))
    if (-not $needsDownload) { return }

    if ((Test-Path $dataFile) -and $expectedRev -and ($currentRev -ne $expectedRev)) {
        Write-AppLog "Haas-Ja モデルを最新版に更新しています ($SizeLabel)..." "INFO"
    } else {
        Write-AppLog "Haas-Ja モデルを準備しています ($SizeLabel)..." "INFO"
    }
    $dlScript = Join-Path $ProjectRoot "scripts\download_models.py"
    if (Test-Path $dlScript) {
        $pinfoDl = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfoDl.FileName = $VenvPython
        $pinfoDl.Arguments = "-B `"$dlScript`" --minimal $Flag"
        $pinfoDl.WorkingDirectory = $ProjectRoot
        $pinfoDl.RedirectStandardOutput = $true
        $pinfoDl.RedirectStandardError = $true
        $pinfoDl.UseShellExecute = $false
        $pinfoDl.CreateNoWindow = $true
        $pinfoDl.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
        $procDl = [System.Diagnostics.Process]::Start($pinfoDl)
        Wait-ProcessWithUiPump -Proc $procDl -LogPrefix "[Haas-Ja取得]"
        Protect-ModelFiles
    }
}

# --- 案3: 自律セルフヒーリング (モデル実体サイズ検証 & 自動修復) ---
function Ensure-ModelsIntegrity {
    <#
    .SYNOPSIS
        AIモデルの実体存在・ファイルサイズを検証し、OneDrive による0バイト化や欠落を検知した場合は
        自動で再取得 (自己修復) を行い、ローカル永続保持属性 (+p) を付与します。
    #>
    param(
        [bool]$SilentIfReady = $false,
        [bool]$SkipVenvRepair = $false
    )
    try {
        $modelsDir = Join-Path $ProjectRoot "models"
        if (-not (Test-Path $modelsDir)) {
            New-Item -ItemType Directory -Path $modelsDir -Force | Out-Null
        }

        if (Test-ModelsReady) {
            Protect-ModelFiles
            if (-not $SilentIfReady) {
                Write-AppLog "✔ Core AI モデル実体を確認しました (完全ポータブル保持)" "INFO"
            }
            return $true
        }

        # 欠落または 0バイト化されている場合は自動修復
        Write-AppLog "⚠ AIモデルの欠落またはオンライン未水和 (0バイト) を検知しました。自動修復を開始します..." "WARN"
        Set-UIState "モデル自己修復中..." $brushOrange $false $false

        # モデル取得に使う .venv (huggingface_hub / httpx 等) が壊れている場合は先に自己修復する
        if (-not $SkipVenvRepair -and -not $script:IsRepairingVenv) {
            $venvOk = Ensure-PythonVenvUpToDate
            if (-not $venvOk) {
                Write-AppLog "Python 仮想環境の修復に失敗したため、モデル自己修復を中止しました。" "WARN"
                Set-UIState "停止中" $brushGray $true $false
                return $false
            }
        }

        $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
        $dlScript = Join-Path $ProjectRoot "scripts\download_models.py"

        if (-not (Test-Path $venvPython)) {
            $venvPython = (where.exe python 2>$null | Select-Object -First 1)
        }

        if ($venvPython -and (Test-Path $dlScript)) {
            for ($attempt = 0; $attempt -lt 2; $attempt++) {
                $pinfoDl = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoDl.FileName = $venvPython
                $pinfoDl.Arguments = "-B `"$dlScript`" --minimal --translators --punct-4class"
                $pinfoDl.WorkingDirectory = $ProjectRoot
                $pinfoDl.RedirectStandardOutput = $true
                $pinfoDl.RedirectStandardError = $true
                $pinfoDl.UseShellExecute = $false
                $pinfoDl.CreateNoWindow = $true
                $pinfoDl.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                $procDl = [System.Diagnostics.Process]::Start($pinfoDl)
                Wait-ProcessWithUiPump -Proc $procDl -LogPrefix "[モデル自己修復]"

                if ($procDl.ExitCode -eq 0) {
                    Protect-ModelFiles
                    Write-AppLog "✔ AIモデルの自己修復が完了しました！" "INFO"
                    Set-UIState "停止中" $brushGray $true $false
                    return $true
                }

                # 1回目の失敗時: .venv 側の破損 (httpx/huggingface_hub 欠落等) なら強制修復して1回だけリトライ
                if ($attempt -eq 0 -and -not $SkipVenvRepair -and -not $script:IsRepairingVenv) {
                    $health = Get-PythonVenvHealth
                    if (-not $health.healthy) {
                        Write-AppLog "⚠ モデル取得中に Python 仮想環境の不整合を検知しました。強制修復して再試行します..." "WARN"
                        $repaired = Ensure-PythonVenvUpToDate -ForceRepair $true
                        if ($repaired) {
                            $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
                            continue
                        }
                    }
                }

                Write-AppLog "❌ AIモデルの自己修復が完了しませんでした (終了コード: $($procDl.ExitCode))。" "WARN"
                Set-UIState "停止中" $brushGray $true $false
                return $false
            }
        } else {
            Write-AppLog "Python 環境が準備されていないため、モデル自己修復をスキップしました。" "WARN"
            return $false
        }
    } catch {
        Write-AppLog "モデル整合性検証中に例外が発生しました: $_" "WARN"
        return $false
    }
}

$script:LastContainerLogLineCount = 0

# WSL Containers (wslc.exe) パス解決関数 (PATH未登録環境や Program Files 直下も自動検出)
function Get-WslcCommand {
    try {
        $cmd = Get-Command "wslc" -ErrorAction SilentlyContinue
        if ($cmd) { return $cmd.Source }
        $whereCmd = where.exe wslc 2>$null
        if ($whereCmd) { return ($whereCmd -split "`r?`n")[0].Trim() }
    } catch {}

    $knownPaths = @(
        "C:\Program Files\WSL\wslc.exe",
        "$env:LOCALAPPDATA\Microsoft\WindowsApps\wslc.exe",
        "C:\Windows\System32\wslc.exe"
    )
    foreach ($p in $knownPaths) {
        if (Test-Path $p) { return $p }
    }
    return $null
}

$script:WslcCmd = Get-WslcCommand

# コンテナログ更新関数 (logs/container.log に同期出力し、GUIにも新着行を反映)
function Update-ContainerLogFile {
    param([bool]$EchoToGui = $true)
    if (-not $script:WslcCmd) { return }
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $script:WslcCmd
        $pinfo.Arguments = "logs $ContainerName"
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $rawLogs = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(1500) | Out-Null

        if ($rawLogs) {
            $lines = $rawLogs -split "[\r\n]+"
            $validLines = [System.Collections.Generic.List[string]]::new()
            foreach ($line in $lines) {
                $lStr = "$line"
                if ($lStr.Trim() -and $lStr -notmatch "Error: No such container" -and $lStr -notmatch "failed to find container" -and $lStr -notmatch "Error response from daemon") {
                    $validLines.Add($lStr.Trim())
                }
            }
            if ($validLines.Count -gt $script:LastContainerLogLineCount) {
                $text = ($validLines -join "`r`n") + "`r`n"
                [System.IO.File]::WriteAllText($ContainerLogFile, $text, [System.Text.Encoding]::UTF8)

                if ($EchoToGui -and $logTextBox) {
                    $newContainerLines = [System.Collections.Generic.List[string]]::new()
                    for ($i = $script:LastContainerLogLineCount; $i -lt $validLines.Count; $i++) {
                        $item = $validLines[$i]
                        if ($item.Trim()) {
                            $newContainerLines.Add("[コンテナ] $item")
                        }
                    }
                    if ($newContainerLines.Count -gt 0) {
                        Write-AppLogBatch -Messages $newContainerLines -Level "CONTAINER"
                    }
                }
                $script:LastContainerLogLineCount = $validLines.Count
            }
        }
    } catch {}
}

# XAML 定義
[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Hayamimi Live ランチャー (GUI v2.6.7)"
        Height="780" Width="780"
        MinHeight="680" MinWidth="720"
        WindowStartupLocation="CenterScreen"
        ResizeMode="CanResizeWithGrip"
        Background="#0B0F17"
        Foreground="#ECE5D8">
    <Window.Resources>
        <FontFamily x:Key="MainFont">Yu Gothic UI, 'Segoe UI', Meiryo UI, sans-serif</FontFamily>
        <FontFamily x:Key="MonoFont">'Cascadia Code', Consolas, monospace</FontFamily>
        
        <!-- 基本ボタンスタイル (丸み・ホバー微発光) -->
        <Style TargetType="Button">
            <Setter Property="FontFamily" Value="{StaticResource MainFont}"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="Padding" Value="14,8"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="border"
                                Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="7"
                                Padding="{TemplateBinding Padding}"
                                SnapsToDevicePixels="True">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="border" Property="Opacity" Value="0.90"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="border" Property="Opacity" Value="0.75"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="border" Property="Opacity" Value="0.35"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid Margin="20,18,20,18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/> <!-- ヘッダー (Row 0) -->
            <RowDefinition Height="Auto"/> <!-- ステータス &amp; 設定カード (Row 1) -->
            <RowDefinition Height="Auto"/> <!-- 操作ボタンエリア (Row 2) -->
            <RowDefinition Height="Auto"/> <!-- Web画面クイックリンク (Row 3) -->
            <RowDefinition Height="*"/>    <!-- ログコンソール (Row 4, 伸縮) -->
        </Grid.RowDefinitions>

        <!-- 0. ヘッダー -->
        <Border Grid.Row="0" Margin="0,0,0,14" Padding="0,0,0,12" BorderBrush="#1E2638" BorderThickness="0,0,0,1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Orientation="Vertical">
                    <StackPanel Orientation="Horizontal">
                        <TextBlock Text="Hayamimi Live" FontSize="26" FontWeight="ExtraBold" Foreground="#F8FAFC" FontFamily="{StaticResource MainFont}"/>
                        <TextBlock Text=" (早耳 Live)" FontSize="22" FontWeight="Bold" Foreground="#FF6B4A" FontFamily="{StaticResource MainFont}" Margin="6,2,0,0"/>
                    </StackPanel>
                    <TextBlock Text="リアルタイム音声認識 &amp; 多言語同時翻訳 (ローカル完結・高速ASR)" 
                               FontSize="12" Foreground="#8B949E" Margin="2,4,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                    <Border x:Name="GpuBadgeBorder" Background="#0C241E" CornerRadius="12" Padding="12,5" Margin="0,0,8,0" BorderBrush="#10B981" BorderThickness="1">
                        <TextBlock x:Name="GpuBadge" Text="⚡ GPU: 検出中..." FontSize="11" Foreground="#10B981" FontWeight="SemiBold"/>
                    </Border>
                    <Border Background="#1E1B4B" CornerRadius="12" Padding="10,5" Margin="0,0,8,0" BorderBrush="#4338CA" BorderThickness="1">
                        <TextBlock x:Name="VersionBadge" Text="GUI v2.6.7" FontSize="11" Foreground="#A5B4FC" FontWeight="Bold" FontFamily="{StaticResource MonoFont}"/>
                    </Border>
                    <Border Background="#141B2D" CornerRadius="12" Padding="10,5" BorderBrush="#253350" BorderThickness="1">
                        <TextBlock x:Name="RuntimeBadge" Text="Python venv" FontSize="11" Foreground="#38BDF8" FontWeight="SemiBold"/>
                    </Border>
                </StackPanel>
            </Grid>
        </Border>

        <!-- 1. ステータス &amp; 設定カード -->
        <Border Grid.Row="1" Background="#131924" CornerRadius="10" Padding="16,14" Margin="0,0,0,14" BorderBrush="#21293B" BorderThickness="1">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/> <!-- 実行基盤セレクター -->
                    <RowDefinition Height="Auto"/> <!-- 状態表示行 -->
                    <RowDefinition Height="Auto"/> <!-- プログレスバー -->
                    <RowDefinition Height="Auto"/> <!-- アラートバナー -->
                    <RowDefinition Height="Auto"/> <!-- フッター情報 -->
                </Grid.RowDefinitions>

                <!-- 実行基盤 & 推論設定 セレクター (集約・整列) -->
                <Border Grid.Row="0" Margin="0,0,0,12" Background="#0D111A" CornerRadius="8" Padding="14,10" BorderBrush="#1E2638" BorderThickness="1">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>
                        <!-- 実行基盤 -->
                        <Grid Grid.Row="0" Margin="0,0,0,8">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="実行基盤:" FontSize="12" FontWeight="SemiBold" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,16,0" Width="68"/>
                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                <RadioButton x:Name="RbModeVenv" Content="🐍 Python venv (ネイティブ / 推奨)" GroupName="EngineMode" Foreground="#F1F5F9" FontSize="12.5" Margin="0,0,24,0" VerticalAlignment="Center" Cursor="Hand"/>
                                <RadioButton x:Name="RbModeWslc" Content="📦 WSL Containers (WSL3 コンテナ)" GroupName="EngineMode" Foreground="#F1F5F9" FontSize="12.5" VerticalAlignment="Center" Cursor="Hand"/>
                            </StackPanel>
                        </Grid>
                        <!-- 推論設定 (CPU/NPU) -->
                        <Grid Grid.Row="1">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>
                            <TextBlock Text="推論設定:" FontSize="12" FontWeight="SemiBold" Foreground="#94A3B8" VerticalAlignment="Center" Margin="0,0,16,0" Width="68"/>
                            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                <RadioButton x:Name="RbDeviceCpu" Content="⚙ CPU 起動" GroupName="DeviceMode" Foreground="#F1F5F9" FontSize="12.5" Margin="0,0,24,0" VerticalAlignment="Center" Cursor="Hand"/>
                                <RadioButton x:Name="RbDeviceNpu" Content="⚡ NPU 起動 (実験的)" GroupName="DeviceMode" Foreground="#F1F5F9" FontSize="12.5" Margin="0,0,24,0" VerticalAlignment="Center" Cursor="Hand" Visibility="Collapsed"/>
                                <RadioButton x:Name="RbDeviceGpu" Content="🔥 GPU 起動 (実験的 / LoRA)" GroupName="DeviceMode" Foreground="#F1F5F9" FontSize="12.5" VerticalAlignment="Center" Cursor="Hand" Visibility="Collapsed"/>
                            </StackPanel>
                        </Grid>
                    </Grid>
                </Border>

                <!-- 状態表示行 -->
                <Grid Grid.Row="1" Margin="2,0,2,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    
                    <Ellipse x:Name="StatusLed" Grid.Column="0" Width="14" Height="14" Fill="#64748B" Margin="0,0,12,0" VerticalAlignment="Center"/>
                    
                    <StackPanel Grid.Column="1" VerticalAlignment="Center">
                        <TextBlock x:Name="StatusLabel" Text="実行状態" FontSize="11" Foreground="#64748B"/>
                        <TextBlock x:Name="StatusText" Text="停止中" FontSize="16" FontWeight="Bold" Foreground="#F8FAFC" Margin="0,2,0,0"/>
                    </StackPanel>

                    <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                        <Border Background="#1A2234" CornerRadius="6" Padding="10,4" Margin="0,0,8,0" BorderBrush="#26334D" BorderThickness="1">
                            <TextBlock Text="HTTP: 8833" FontSize="11" Foreground="#94A3B8" FontFamily="{StaticResource MonoFont}"/>
                        </Border>
                        <Border Background="#1A2234" CornerRadius="6" Padding="10,4" BorderBrush="#26334D" BorderThickness="1">
                            <TextBlock Text="WS: 8766" FontSize="11" Foreground="#94A3B8" FontFamily="{StaticResource MonoFont}"/>
                        </Border>
                    </StackPanel>
                </Grid>

                <!-- 初期化・モデルダウンロード プログレスバー -->
                <ProgressBar x:Name="InitProgressBar" Grid.Row="2" Height="4" Margin="0,10,0,2" Foreground="#10B981" Background="#0D111A" BorderThickness="0" IsIndeterminate="True" Visibility="Collapsed"/>

                <!-- アシスト・診断バナー (必要な時だけアクションボタンを1箇所に集約表示) -->
                <Border x:Name="WslcAlertBanner" Grid.Row="3" Margin="0,10,0,0" Padding="12,10" Background="#241315" BorderBrush="#EF4444" BorderThickness="1" CornerRadius="8" Visibility="Collapsed">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" VerticalAlignment="Center">
                            <TextBlock x:Name="WslcAlertTitle" Text="⚠ WSL 3.0 / 仮想化基盤が無効です" FontSize="12.5" FontWeight="Bold" Foreground="#F87171"/>
                            <TextBlock x:Name="WslcAlertDesc" Text="hayamimi の実行に必要な仮想化機能と WSL 3.0 を自動セットアップできます。" FontSize="11.5" Foreground="#CBD5E1" Margin="0,3,0,0" TextWrapping="Wrap"/>
                        </StackPanel>
                        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="12,0,0,0">
                            <Button x:Name="BtnBiosGuide" Content="📖 BIOS 設定ガイド" Background="#334155" Foreground="#F8FAFC" FontSize="11.5" FontWeight="SemiBold" Padding="11,6" Margin="0,0,8,0" Visibility="Collapsed"/>
                            <Button x:Name="BtnUpdateWsl" Content="📥 仮想化 &amp; WSL3 自動設定" Background="#10B981" Foreground="#041E15" FontSize="12" FontWeight="Bold" Padding="14,7"/>
                        </StackPanel>
                    </Grid>
                </Border>

                <!-- フッター &amp; WSL3 追加セットアップボタン (常時アクセス可能) -->
                <Border Grid.Row="4" Margin="0,10,0,0" Padding="10,7" Background="#0D111A" CornerRadius="7" BorderBrush="#1C2434" BorderThickness="1">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Grid.Column="0" Text="💡 リアルタイム翻訳言語（英語・中国語・韓国語等）は Webのマイク画面 (/mic) で自由に変更できます。" 
                                   FontSize="11" Foreground="#8B949E" VerticalAlignment="Center"/>
                        <Button x:Name="BtnInstallWslAlways" Grid.Column="1" Content="📦 WSL 3.0 を追加セットアップ" Background="#1A2234" BorderBrush="#273550" BorderThickness="1" Foreground="#94A3B8" FontSize="11" Padding="10,4" Margin="10,0,0,0" ToolTip="WSL Containers 環境の有効化・インストールを行います"/>
                    </Grid>
                </Border>
            </Grid>
        </Border>

        <!-- 2. 操作ボタンエリア -->
        <Grid Grid.Row="2" Margin="0,0,0,14">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="10"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="1.25*"/>
                <ColumnDefinition Width="10"/>
                <ColumnDefinition Width="1.0*"/>
                <ColumnDefinition Width="10"/>
                <ColumnDefinition Width="1.05*"/>
            </Grid.ColumnDefinitions>

            <!-- 起動ボタン -->
            <Button x:Name="BtnStart" Grid.Row="0" Grid.Column="0" Background="#10B981" Foreground="#041E15" Height="48">
                <StackPanel Orientation="Horizontal">
                    <TextBlock Text="▶" FontSize="16" Margin="0,0,8,0" VerticalAlignment="Center"/>
                    <TextBlock x:Name="BtnStartText" Text="アプリ起動 &amp; Webを開く" FontSize="14.5" FontWeight="Bold" VerticalAlignment="Center"/>
                </StackPanel>
            </Button>

            <!-- 再起動ボタン -->
            <Button x:Name="BtnRestart" Grid.Row="0" Grid.Column="2" Background="#0284C7" Foreground="#FFFFFF" Height="48" ToolTip="実行中のアプリを停止し、ポートや残留プロセスを解放して再起動します">
                <StackPanel Orientation="Horizontal">
                    <TextBlock Text="🔄" FontSize="14" Margin="0,0,6,0" VerticalAlignment="Center"/>
                    <TextBlock x:Name="BtnRestartText" Text="アプリ再起動" FontSize="14.5" FontWeight="Bold" VerticalAlignment="Center"/>
                </StackPanel>
            </Button>

            <!-- 終了ボタン -->
            <Button x:Name="BtnStop" Grid.Row="0" Grid.Column="4" Background="#EF4444" Foreground="#FFFFFF" Height="48" IsEnabled="False">
                <StackPanel Orientation="Horizontal">
                    <TextBlock Text="■" FontSize="15" Margin="0,0,8,0" VerticalAlignment="Center"/>
                    <TextBlock x:Name="BtnStopText" Text="アプリ終了 &amp; 閉じる" FontSize="14.5" FontWeight="Bold" VerticalAlignment="Center"/>
                </StackPanel>
            </Button>

            <!-- アップデート・リビルドエリア -->
            <Grid Grid.Row="2" Grid.ColumnSpan="5">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="8"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="UpdateDescText" Grid.Column="0" Text="※ GitHubの最新コード取得と依存パッケージ更新を行えます。" FontSize="11" Foreground="#64748B" VerticalAlignment="Center"/>
                <Button x:Name="BtnUpdateApp" Grid.Column="1" Background="#141E2E" BorderBrush="#23344D" BorderThickness="1" Foreground="#38BDF8" Height="30" Padding="12,4" FontSize="11" ToolTip="GitHubから最新のソースコードを取得します">
                    <StackPanel Orientation="Horizontal">
                        <TextBlock x:Name="BtnUpdateAppIcon" Text="📥" FontSize="11" Margin="0,0,5,0" VerticalAlignment="Center"/>
                        <TextBlock x:Name="BtnUpdateAppText" Text="本体を最新版に更新" FontSize="11" FontWeight="SemiBold" VerticalAlignment="Center"/>
                    </StackPanel>
                </Button>
                <Button x:Name="BtnRebuild" Grid.Column="3" Background="#141E2E" BorderBrush="#23344D" BorderThickness="1" Foreground="#94A3B8" Height="30" Padding="12,4" FontSize="11" ToolTip="最新のソースコードを反映します">
                    <StackPanel Orientation="Horizontal">
                        <TextBlock Text="🔄" FontSize="11" Margin="0,0,5,0" VerticalAlignment="Center"/>
                        <TextBlock Text="依存パッケージ再導入" FontSize="11" FontWeight="SemiBold" VerticalAlignment="Center"/>
                    </StackPanel>
                </Button>
            </Grid>
        </Grid>

        <!-- 3. Web画面クイックリンク -->
        <Border Grid.Row="3" Background="#111622" CornerRadius="8" Padding="14,9" Margin="0,0,0,14" BorderBrush="#1C2434" BorderThickness="1">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <TextBlock Grid.Column="0" Text="Web画面:" FontSize="12" FontWeight="SemiBold" Foreground="#64748B" VerticalAlignment="Center" Margin="0,0,14,0"/>
                <WrapPanel Grid.Column="1" Orientation="Horizontal">
                    <Button x:Name="BtnOpenMic" Background="#152033" BorderBrush="#2563EB" BorderThickness="1" Foreground="#60A5FA" Padding="11,5" FontSize="11.5" Margin="0,0,10,4">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="🎤" Margin="0,0,6,0" VerticalAlignment="Center"/>
                            <TextBlock Text="マイク入力 (/mic)" FontWeight="SemiBold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                    <Button x:Name="BtnOpenObs" Background="#152033" BorderBrush="#2563EB" BorderThickness="1" Foreground="#60A5FA" Padding="11,5" FontSize="11.5" Margin="0,0,10,4">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="📺" Margin="0,0,6,0" VerticalAlignment="Center"/>
                            <TextBlock Text="OBS字幕 (/)" FontWeight="SemiBold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                    <Button x:Name="BtnOpenDashboard" Background="#152033" BorderBrush="#2563EB" BorderThickness="1" Foreground="#60A5FA" Padding="11,5" FontSize="11.5" Margin="0,0,10,4">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="📊" Margin="0,0,6,0" VerticalAlignment="Center"/>
                            <TextBlock Text="ダッシュボード (/dashboard)" FontWeight="SemiBold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                    <Button x:Name="BtnOpenProfile" Background="#152033" BorderBrush="#2563EB" BorderThickness="1" Foreground="#60A5FA" Padding="11,5" FontSize="11.5" Margin="0,0,10,4">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="👤" Margin="0,0,6,0" VerticalAlignment="Center"/>
                            <TextBlock Text="話者プロファイル (/profile)" FontWeight="SemiBold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                    <Button x:Name="BtnOpenOverlay" Background="#152033" BorderBrush="#0284C7" BorderThickness="1" Foreground="#38BDF8" Padding="11,5" FontSize="11.5" Margin="0,0,10,4">
                        <StackPanel Orientation="Horizontal">
                            <TextBlock Text="🖥️" Margin="0,0,6,0" VerticalAlignment="Center"/>
                            <TextBlock Text="透過デスクトップ字幕" FontWeight="SemiBold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>
                </WrapPanel>
            </Grid>
        </Border>

        <!-- 4. ログコンソール (MinHeight 240px、タイトルとボタン群の絶対非重複グリッド) -->
        <Border Grid.Row="4" Background="#090D14" CornerRadius="8" BorderBrush="#1C2433" BorderThickness="1" MinHeight="240">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="*"/>
                </Grid.RowDefinitions>
                
                <!-- ログヘッダーバー -->
                <Border Grid.Row="0" Background="#0F1420" Padding="12,7" CornerRadius="8,8,0,0" BorderBrush="#1C2433" BorderThickness="0,0,0,1">
                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="Auto"/>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                            <TextBlock Text="📋 実行ログ" FontSize="12" FontWeight="Bold" Foreground="#94A3B8" VerticalAlignment="Center"/>
                            <TextBlock Text=" (リアルタイム出力)" FontSize="10.5" Foreground="#64748B" Margin="6,1,0,0" VerticalAlignment="Center"/>
                        </StackPanel>
                        
                        <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                            <Button x:Name="BtnOpenPythonLog" Background="#152033" BorderBrush="#23344D" BorderThickness="1" Foreground="#38BDF8" Padding="7,3" Margin="0,0,5,0" FontSize="11" ToolTip="Python実行ログ (logs/python.log) を開く">
                                <TextBlock Text="📄 python.log"/>
                            </Button>
                            <Button x:Name="BtnOpenContainerLog" Background="#152033" BorderBrush="#23344D" BorderThickness="1" Foreground="#38BDF8" Padding="7,3" Margin="0,0,5,0" FontSize="11" ToolTip="コンテナログ (logs/container.log) を開く">
                                <TextBlock Text="📦 container.log"/>
                            </Button>
                            <Button x:Name="BtnOpenLauncherLog" Background="#152033" BorderBrush="#23344D" BorderThickness="1" Foreground="#38BDF8" Padding="7,3" Margin="0,0,5,0" FontSize="11" ToolTip="ランチャーログ (logs/launcher.log) を開く">
                                <TextBlock Text="🚀 launcher.log"/>
                            </Button>
                            <Button x:Name="BtnOpenLogsDir" Background="#152033" BorderBrush="#23344D" BorderThickness="1" Foreground="#94A3B8" Padding="7,3" Margin="0,0,5,0" FontSize="11" ToolTip="logs フォルダをエクスプローラーで開く">
                                <TextBlock Text="📁 logsフォルダ"/>
                            </Button>
                            <Button x:Name="BtnClearLog" Background="#152033" BorderBrush="#23344D" BorderThickness="1" Foreground="#64748B" Padding="7,3" FontSize="11" ToolTip="画面上のログ表示をクリア">
                                <TextBlock Text="🧹 クリア"/>
                            </Button>
                        </StackPanel>
                    </Grid>
                </Border>
                
                <!-- ログ表示エリア -->
                <ScrollViewer Grid.Row="1" x:Name="LogScrollViewer" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" Margin="10,8">
                    <TextBox x:Name="LogTextBox"
                             Background="Transparent"
                             Foreground="#94A3B8"
                             BorderThickness="0"
                             IsReadOnly="True"
                             TextWrapping="Wrap"
                             FontFamily="{StaticResource MonoFont}"
                             FontSize="11.5"
                             CaretBrush="Transparent"/>
                </ScrollViewer>
            </Grid>
        </Border>
    </Grid>
</Window>
"@

$reader = [System.Xml.XmlNodeReader]::new($xaml)
$window = [System.Windows.Markup.XamlReader]::Load($reader)

# --- WPF UIスレッド未処理例外の安全捕捉 (プロセスクラッシュ完全防止) ---
$window.Dispatcher.Add_UnhandledExceptionFilter({
    param($eventSender, $e)
    try {
        $e.RequestCatch = $true
    } catch {}
})
$window.Dispatcher.Add_UnhandledException({
    param($eventSender, $e)
    try {
        Write-AppLog "UIエラーが発生しましたが回復しました: $($e.Exception.GetType().Name): $($e.Exception.Message)`r`n$($e.Exception.StackTrace)" "ERROR"
        $e.Handled = $true
    } catch {}
})

# コントロール取得
$rbModeVenv = $window.FindName("RbModeVenv")
$rbModeWslc = $window.FindName("RbModeWslc")
$rbDeviceCpu = $window.FindName("RbDeviceCpu")
$rbDeviceNpu = $window.FindName("RbDeviceNpu")
$rbDeviceGpu = $window.FindName("RbDeviceGpu")
$btnSetupEnv = $window.FindName("BtnSetupEnv")
$statusLabel = $window.FindName("StatusLabel")
$statusLed = $window.FindName("StatusLed")
$statusText = $window.FindName("StatusText")
$runtimeBadge = $window.FindName("RuntimeBadge")
$versionBadge = $window.FindName("VersionBadge")
if ($versionBadge) {
    $versionBadge.Text = $version
}
$window.Title = "Hayamimi Live (早耳 Live) ランチャー ($version)"
$btnStart = $window.FindName("BtnStart")
$btnStartText = $window.FindName("BtnStartText")
$btnRestart = $window.FindName("BtnRestart")
$btnRestartText = $window.FindName("BtnRestartText")
$btnStop = $window.FindName("BtnStop")
$btnStopText = $window.FindName("BtnStopText")
$btnUpdateApp = $window.FindName("BtnUpdateApp")
$btnUpdateAppText = $window.FindName("BtnUpdateAppText")
$btnUpdateAppIcon = $window.FindName("BtnUpdateAppIcon")
$updateDescText = $window.FindName("UpdateDescText")
$btnRebuild = $window.FindName("BtnRebuild")
$btnOpenMic = $window.FindName("BtnOpenMic")
$btnOpenObs = $window.FindName("BtnOpenObs")
$btnOpenDashboard = $window.FindName("BtnOpenDashboard")
$btnOpenProfile = $window.FindName("BtnOpenProfile")
$btnOpenOverlay = $window.FindName("BtnOpenOverlay")
$logTextBox = $window.FindName("LogTextBox")
$logScrollViewer = $window.FindName("LogScrollViewer")
$btnClearLog = $window.FindName("BtnClearLog")
$btnOpenPythonLog = $window.FindName("BtnOpenPythonLog")
$btnOpenContainerLog = $window.FindName("BtnOpenContainerLog")
$btnOpenLauncherLog = $window.FindName("BtnOpenLauncherLog")
$btnOpenLogsDir = $window.FindName("BtnOpenLogsDir")
$wslcAlertBanner = $window.FindName("WslcAlertBanner")
$wslcAlertTitle = $window.FindName("WslcAlertTitle")
$wslcAlertDesc = $window.FindName("WslcAlertDesc")
$btnUpdateWsl = $window.FindName("BtnUpdateWsl")
$btnBiosGuide = $window.FindName("BtnBiosGuide")
$gpuBadge = $window.FindName("GpuBadge")
$gpuBadgeBorder = $window.FindName("GpuBadgeBorder")
$initProgressBar = $window.FindName("InitProgressBar")
$btnInstallWslAlways = $window.FindName("BtnInstallWslAlways")
$updateDescText = $window.FindName("UpdateDescText")

# 実行基盤 & 推論デバイス状態変数
$script:CurrentEngineMode = "Venv" # "Venv" または "Wslc"
$script:CurrentDeviceMode = "Cpu"  # "Cpu" または "Gpu" (デフォルトは安全・省リソースな CPU)
$script:GpuShortName = ""
$script:ConfigFile = Join-Path $ProjectRoot "config\launcher_config.json"
$script:ProcPython = $null
$script:PythonLogFile = Join-Path $LogsDir "python.log"
$script:PythonExe = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
$script:LastPythonLogLineCount = 0
$script:LastPythonLogByteOffset = 0L

# ランタイムバッジ
$psVer = $PSVersionTable.PSVersion.Major
if ($psVer -ge 7) {
    $runtimeBadge.Text = "PowerShell 7 (pwsh)"
} else {
    $runtimeBadge.Text = "PowerShell 5.1"
}

# ブラシ定義 (モダンカラーパレット)
$brushGray   = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#64748B")
$brushGreen  = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#10B981")
$brushOrange = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F59E0B")
$brushRed    = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#EF4444")
$brushBlue   = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#38BDF8")

$script:HasNvidiaGpu = $false
$script:HasNpu = $false
$script:NpuName = ""

# デバイスバッジ表示の更新 (選択中のモードと連動)
function Update-DeviceBadgeDisplay {
    if ($script:CurrentDeviceMode -eq "Gpu" -and $script:HasNvidiaGpu) {
        $name = if ($script:GpuShortName) { $script:GpuShortName } else { "NVIDIA GPU" }
        if ($gpuBadge) {
            $gpuBadge.Text = "🔥 GPU 起動: $name (Whisper+LoRA)"
            $gpuBadge.Foreground = $brushOrange
        }
        if ($gpuBadgeBorder) {
            $gpuBadgeBorder.BorderBrush = $brushOrange
            $gpuBadgeBorder.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#2D1B06")
        }
    } elseif ($script:CurrentDeviceMode -eq "Npu" -and $script:HasNpu) {
        $name = if ($script:NpuName) { $script:NpuName } else { "NPU" }
        if ($gpuBadge) {
            $gpuBadge.Text = "⚡ NPU 起動 (実験的): $name"
            $gpuBadge.Foreground = $brushGreen
        }
        if ($gpuBadgeBorder) {
            $gpuBadgeBorder.BorderBrush = $brushGreen
            $gpuBadgeBorder.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#0C241E")
        }
    } else {
        # CPU モード
        if ($gpuBadge) {
            $gpuBadge.Text = "⚙ CPU 起動 (ReazonSpeech)"
            $gpuBadge.Foreground = $brushBlue
        }
        if ($gpuBadgeBorder) {
            $gpuBadgeBorder.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#0284C7")
            $gpuBadgeBorder.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#0F1E33")
        }
    }
}

# ハードウェア (NPU / メイン GPU) 状態の検出とラジオボタン・バッジ更新
function Update-GpuDeviceBadge {
    try {
        # 1. NPU (Neural Processing Unit) の高速検出
        # 注意: OpenVINO NPU は Intel AI Boost (VEN_8086) 専用です。
        # 全 PnP デバイス走査 (約4秒) を避け、ComputeAccelerator クラスレジストリが存在する場合のみ対象クラスを照会します。
        $npu = $null
        $amdNpu = $null
        $caClassKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{f01a9d53-3ff6-48d2-9f97-c8a7004be10c}"
        $hasAccelReg = $false
        if (Test-Path $caClassKey) {
            $subKeys = Get-ChildItem -LiteralPath $caClassKey -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' }
            if (@($subKeys).Count -gt 0) { $hasAccelReg = $true }
        }

        if ($hasAccelReg) {
            $accelDevs = @()
            try {
                $pnpCmd = Get-Command Get-PnpDevice -ErrorAction SilentlyContinue
                if ($pnpCmd) {
                    $accelDevs = @(Get-PnpDevice -Class 'ComputeAccelerator' -Status 'OK' -ErrorAction SilentlyContinue | ForEach-Object {
                        [PSCustomObject]@{
                            Name        = $_.FriendlyName
                            PNPDeviceID = $_.InstanceId
                            PNPClass    = $_.Class
                            Status      = $_.Status
                        }
                    })
                } else {
                    $accelDevs = @(Get-CimInstance Win32_PnPEntity -Filter "PNPClass = 'ComputeAccelerator'" -ErrorAction SilentlyContinue)
                }
            } catch {}

            $npu = $accelDevs | Where-Object {
                $_.Status -eq "OK" -and
                $_.Name -notmatch "AMD" -and
                $_.PNPDeviceID -notmatch "VEN_1002" -and
                ($_.Name -match "Intel|AI Boost|\bNPU\b" -or $_.PNPDeviceID -match "VEN_8086")
            } | Select-Object -First 1

            $amdNpu = $accelDevs | Where-Object {
                ($_.Name -match "AMD" -or $_.PNPDeviceID -match "VEN_1002")
            } | Select-Object -First 1
        }

        if ($amdNpu) {
            Write-AppLog "ℹ AMD NPU 検出 ($($amdNpu.Name)): OpenVINO 未対応のため NPU 起動は非表示とし、高速な CPU 起動 (ReazonSpeech) を適用します" "INFO"
        }

        if ($npu -and $npu.Status -eq "OK") {
            $script:HasNpu = $true
            $script:NpuName = $npu.Name
            if ($rbDeviceNpu) {
                $rbDeviceNpu.IsEnabled = $true
                $rbDeviceNpu.Visibility = [System.Windows.Visibility]::Visible
                $rbDeviceNpu.Content = "⚡ NPU 起動 (実験的)"
                $rbDeviceNpu.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#F1F5F9")
                $rbDeviceNpu.Opacity = 1.0
                $rbDeviceNpu.Cursor = [System.Windows.Input.Cursors]::Hand
                $rbDeviceNpu.ToolTip = "NPU: $($npu.Name) (日本語を Haas-Ja で NPU 認識。CPU 負荷が下がります)"
            }
            Write-AppLog "✔ NPU 検出: $($npu.Name) (日本語の認識を NPU で実行できます)" "INFO"
        } else {
            $script:HasNpu = $false
            $script:NpuName = ""
            if ($rbDeviceNpu) {
                $rbDeviceNpu.IsEnabled = $false
                # NPU 非搭載または AMD 環境では完全非表示にして UI をすっきり整理
                $rbDeviceNpu.Visibility = [System.Windows.Visibility]::Collapsed
            }
            if ($rbDeviceCpu) {
                $rbDeviceCpu.IsChecked = $true
            }
            $script:CurrentDeviceMode = "Cpu"
            Write-AppLog "ℹ NPU 未検出 (または非対応): CPU 起動モード (ReazonSpeech) で動作します" "INFO"
        }

        # 2. メイン GPU の検出と保護確認 / GPU 起動オプション制御 (NVIDIA CUDA 専用)
        # AMD Radeon GPU は Windows 版 CUDA / LoRA 非対応のため、GPU 起動モードを非表示 (Collapsed) にします。
        $gpus = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue
        $nvidiaGpu = $gpus | Where-Object {
            ($_.Name -match "NVIDIA|GeForce|RTX|GTX|Quadro|Tesla") -and
            ($_.PNPDeviceID -match "VEN_10DE" -or $_.AdapterCompatibility -match "NVIDIA") -and
            ($_.Name -notmatch "AMD|Radeon|Intel")
        } | Select-Object -First 1

        $amdGpu = $gpus | Where-Object {
            ($_.Name -match "AMD|Radeon" -or $_.PNPDeviceID -match "VEN_1002")
        } | Select-Object -First 1
        if ($amdGpu -and -not $nvidiaGpu) {
            Write-AppLog "ℹ AMD GPU 検出 ($($amdGpu.Name)): CUDA / LoRA 非対応のため GPU 起動は非表示とし、超低遅延な CPU 起動 (ReazonSpeech) を適用します" "INFO"
        }

        if ($nvidiaGpu) {
            $script:HasNvidiaGpu = $true
            $script:GpuShortName = $nvidiaGpu.Name -replace "NVIDIA\s*", ""
            if ($rbDeviceGpu) {
                $rbDeviceGpu.IsEnabled = $true
                $rbDeviceGpu.Visibility = [System.Windows.Visibility]::Visible
                $rbDeviceGpu.ToolTip = "GPU: $($nvidiaGpu.Name) (Whisper + LoRA 高精度モード / 実験的)"
            }
            Write-AppLog "✔ メイン GPU 検出: $($nvidiaGpu.Name) (GPU 起動 LoRA オプション利用可能)" "INFO"
        } else {
            $script:HasNvidiaGpu = $false
            if ($rbDeviceGpu) {
                $rbDeviceGpu.IsEnabled = $false
                $rbDeviceGpu.Visibility = [System.Windows.Visibility]::Collapsed
            }
        }

        Update-DeviceBadgeDisplay
    } catch {
        $script:HasNpu = $false
        $script:NpuName = ""
        if ($rbDeviceNpu) {
            $rbDeviceNpu.IsEnabled = $false
            $rbDeviceNpu.Visibility = [System.Windows.Visibility]::Collapsed
        }
        if ($rbDeviceCpu) {
            $rbDeviceCpu.IsChecked = $true
        }
        $script:CurrentDeviceMode = "Cpu"
    }
}

# ポート使用状況チェック関数 (競合事前検知)
function Test-PortInUse {
    param([int]$Port)
    try {
        $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
        $tcp.Start()
        $tcp.Stop()
        return $false
    } catch {
        return $true
    }
}

function Set-UIState {
    param([string]$State, [System.Windows.Media.Brush]$Brush, [bool]$CanStart, [bool]$CanStop, [object]$CanRestart = $null)
    $statusText.Text = $State
    $statusLed.Fill = $Brush
    $btnStart.IsEnabled = $CanStart
    $btnStop.IsEnabled = $CanStop
    if ($btnRestart) {
        if ($null -ne $CanRestart) {
            $btnRestart.IsEnabled = [bool]$CanRestart
        } else {
            $btnRestart.IsEnabled = ($CanStart -or $CanStop)
        }
    }
}

# 安全な確認ダイアログ表示関数 (Ownerウィンドウ明示 & 例外フォールバック)
function Show-AppConfirm {
    param(
        [string]$Message,
        [string]$Title = "確認 - Hayamimi Live",
        [System.Windows.MessageBoxButton]$Buttons = [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]$Icon = [System.Windows.MessageBoxImage]::Question
    )
    try {
        if ($window -and $window.IsVisible) {
            return [System.Windows.MessageBox]::Show($window, $Message, $Title, $Buttons, $Icon)
        } else {
            return [System.Windows.MessageBox]::Show($Message, $Title, $Buttons, $Icon)
        }
    } catch {
        Write-AppLog "確認ダイアログの表示をスキップし、処理を続行します: $_" "WARN"
        return [System.Windows.MessageBoxResult]::Yes
    }
}

# 仮想化・Hypervisor 状態のインテリジェント診断 (Hyper-V稼働時のWMI False偽陽性を完全防止)
function Get-VirtualizationDiagnostic {
    $diag = [PSCustomObject]@{
        HypervisorPresent = $false
        FirmwareVirtualization = $null
        CpuName = ""
        CpuVendor = "Unknown"
        IsReady = $false
        Reason = ""
        Details = ""
    }

    # 1. CPU 情報およびベンダーの取得
    try {
        $proc = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proc) {
            $diag.CpuName = "$($proc.Name)".Trim()
            $diag.FirmwareVirtualization = $proc.VirtualizationFirmwareEnabled
            if ($proc.Manufacturer -match "Intel" -or $proc.Name -match "Intel") {
                $diag.CpuVendor = "Intel"
            } elseif ($proc.Manufacturer -match "AMD" -or $proc.Name -match "AMD|Ryzen") {
                $diag.CpuVendor = "AMD"
            }
        }
    } catch {}

    # 2. Hypervisor の稼働確認
    # (※ Windows 10/11 で Hyper-V/VBS が動作している場合、Win32_Processor の VirtualizationFirmwareEnabled は
    #     WMI 仕様により必ず False または null になるため、HypervisorPresent が True の場合は CPU 仮想化は確実に有効である)
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs) {
            $diag.HypervisorPresent = [bool]$cs.HypervisorPresent
        }
    } catch {}

    # 3. WSL Containers / HCS スモークテスト最優先判定 (実動作確認)
    $testWslc = Get-WslcCommand
    if ($testWslc) {
        try {
            $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfo.FileName = $testWslc
            $pinfo.Arguments = "images"
            $pinfo.RedirectStandardOutput = $true
            $pinfo.RedirectStandardError = $true
            $pinfo.UseShellExecute = $false
            $pinfo.CreateNoWindow = $true
            $procWslc = [System.Diagnostics.Process]::Start($pinfo)
            $stdout = $procWslc.StandardOutput.ReadToEnd()
            $stderr = $procWslc.StandardError.ReadToEnd()
            $procWslc.WaitForExit(2000) | Out-Null

            $combined = "$stdout $stderr"
            if ($procWslc.ExitCode -eq 0 -and $combined -notmatch "HCS_E_SERVICE_NOT_AVAILABLE|0x80370102|service is not available") {
                # wslc images が正常に動作するなら、ハードウェア仮想化も HCS も 100% 準備完了
                $diag.IsReady = $true
                return $diag
            }

            if ($combined -match "HCS_E_SERVICE_NOT_AVAILABLE|0x80370102|必要な機能がインストールされていない|service is not available") {
                $diag.Reason = "HcsServiceUnavailable"
                $diag.Details = "HCS_E_SERVICE_NOT_AVAILABLE"
                return $diag
            }
        } catch {}
    }

    # 4. 本当に BIOS で無効な場合のみ検出 (Hypervisor が動いておらず、かつ Firmware で無効と返された場合)
    if (-not $diag.HypervisorPresent -and $diag.FirmwareVirtualization -eq $false) {
        $diag.Reason = "BiosDisabled"
        return $diag
    }

    # 5. vmcompute サービス (Hyper-V Host Compute Service / VirtualMachinePlatform) の存在確認
    $hasVmCompute = (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\vmcompute")
    if (-not $hasVmCompute) {
        $diag.Reason = "WindowsFeatureDisabled"
        return $diag
    }

    # 6. Hypervisor が稼働していれば Ready
    if ($diag.HypervisorPresent) {
        $diag.IsReady = $true
        return $diag
    }

    $diag.IsReady = $true
    return $diag
}

# BIOS / UEFI 仮想化有効化ガイドのポップアップ表示
function Show-BiosVirtualizationGuide {
    param([object]$Diag)
    $cpuVendor = if ($Diag -and $Diag.CpuVendor) { $Diag.CpuVendor } else { "Intel" }
    
    $settingName = if ($cpuVendor -eq "AMD") {
        "「SVM Mode」または「AMD-V / SVM」"
    } else {
        "「Intel Virtualization Technology (VT-x)」または「Intel (VMX)」"
    }

    $cpuDesc = if ($Diag -and $Diag.CpuName) { $Diag.CpuName } else { "お使いの CPU" }

    $guideMsg = "【CPU ハードウェア仮想化が無効です】`r`n`r`n" +
               "hayamimi (WSL Containers) を実行するには、PC の BIOS/UEFI 設定で仮想化支援機能を有効化（Enabled）にする必要があります。`r`n`r`n" +
               "■ 検出された CPU: $cpuDesc`r`n" +
               "■ 設定対象の項目名: $settingName`r`n`r`n" +
               "【有効化の手順】`r`n" +
               "1. PC を再起動し、起動直後にメーカーロゴが表示されたら [F2]、[F12]、または [Delete] キーを連打して BIOS/UEFI 画面を開きます。`r`n" +
               "2. 詳細設定 (Advanced / CPU Configuration / Overclocking) メニューを探します。`r`n" +
               "3. $settingName を見つけ、「有効 (Enabled)」に変更します。`r`n" +
               "4. [F10] キーを押して設定を保存し、PC を通常通り再起動してください。`r`n`r`n" +
               "※ BIOS 設定完了後、この警告は自動的に解消されます。"

    Show-AppConfirm -Message $guideMsg -Title "BIOS/UEFI 仮想化設定ガイド - hayamimi" -Buttons ([System.Windows.MessageBoxButton]::OK) -Icon ([System.Windows.MessageBoxImage]::Information) | Out-Null
}

# WSL3 & 仮想化アラートバナーの状態更新関数
function Update-WslcBannerState {
    $script:WslcCmd = Get-WslcCommand
    $script:VirtDiag = Get-VirtualizationDiagnostic

    if ($script:WslcCmd -and $script:VirtDiag.IsReady) {
        $imgState = Test-ContainerImageUpToDate
        if ($imgState.upToDate) {
            $script:WslcBannerAction = "None"
            if ($wslcAlertBanner) { $wslcAlertBanner.Visibility = "Collapsed" }
            return $true
        }

        if ($imgState.reason -eq "no_image") {
            $script:WslcBannerAction = "BuildImage"
            if ($wslcAlertBanner) {
                $wslcAlertBanner.Visibility = "Visible"
                if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ コンテナイメージが未構築です" }
                if ($wslcAlertDesc) { $wslcAlertDesc.Text = "初回利用前に hayamimi コンテナイメージ (v$($imgState.currentVer)) の構築が必要です。起動時に自動構築されますが、ここから先に構築することもできます。" }
                if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Collapsed" }
                if ($btnUpdateWsl) { $btnUpdateWsl.Content = "📥 コンテナを今すぐ構築" }
            }
        } else {
            $script:WslcBannerAction = "RebuildImage"
            $verDiff = if ($imgState.builtVer) { "v$($imgState.builtVer) → v$($imgState.currentVer)" } else { "旧イメージ → v$($imgState.currentVer)" }
            if ($wslcAlertBanner) {
                $wslcAlertBanner.Visibility = "Visible"
                if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ コンテナイメージが旧バージョンです（更新が必要）" }
                if ($wslcAlertDesc) { $wslcAlertDesc.Text = "最新のソースコード ($verDiff) を反映するため、コンテナイメージの再構築が必要です。「コンテナ起動」で自動更新されますが、ここから先に更新することもできます。" }
                if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Collapsed" }
                if ($btnUpdateWsl) { $btnUpdateWsl.Content = "🔄 コンテナを最新版に更新" }
            }
        }
        return $true
    }

    $script:WslcBannerAction = "InstallWslc"
    if ($wslcAlertBanner) {
        $wslcAlertBanner.Visibility = "Visible"
        if (-not $script:VirtDiag.IsReady -and $script:VirtDiag.Reason -eq "BiosDisabled") {
            if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ CPUの仮想化支援 (BIOS: VT-x / AMD-V) が無効です" }
            if ($wslcAlertDesc) { $wslcAlertDesc.Text = "BIOS/UEFI で $($script:VirtDiag.CpuVendor) 仮想化設定を有効化してください。未設定のままではコンテナを起動できません。" }
            if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Visible" }
            if ($btnUpdateWsl) { $btnUpdateWsl.Content = "📥 仮想化 & WSL3 を自動設定" }
        } elseif (-not $script:VirtDiag.IsReady -and $script:VirtDiag.Reason -eq "HcsServiceUnavailable") {
            if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ 仮想化基盤 (HCS) が未準備です (PC再起動が必要です)" }
            if ($wslcAlertDesc) { $wslcAlertDesc.Text = "仮想化機能のインストール後に「PCの再起動」が行われていません。PCを再起動するか、修復を実行してください。" }
            if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Visible" }
            if ($btnUpdateWsl) { $btnUpdateWsl.Content = "📥 仮想化基盤 & WSL3 を修復" }
        } elseif (-not $script:VirtDiag.IsReady -and $script:VirtDiag.Reason -eq "WindowsFeatureDisabled") {
            if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ Windows の仮想化基盤 (VirtualMachinePlatform) が無効です" }
            if ($wslcAlertDesc) { $wslcAlertDesc.Text = "WSL Containers の実行には Windows の仮想マシンプラットフォームが必要です。ワンクリックで自動有効化できます。" }
            if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Collapsed" }
            if ($btnUpdateWsl) { $btnUpdateWsl.Content = "📥 仮想化基盤 & WSL3 を有効化" }
        } else {
            if ($wslcAlertTitle) { $wslcAlertTitle.Text = "⚠ WSL 3.0 (WSL Containers) がインストールされていません" }
            if ($wslcAlertDesc) { $wslcAlertDesc.Text = "hayamimi の実行に必要な WSL 3.0 をワンクリックで自動インストールできます。" }
            if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Collapsed" }
            if ($btnUpdateWsl) { $btnUpdateWsl.Content = "📥 WSL3 を自動インストール" }
        }
    }
    return $false
}

# 設定ファイル (config/launcher_config.json) の読み込み
function Get-SavedLauncherConfig {
    if (Test-Path $script:ConfigFile) {
        try {
            $content = Get-Content -Path $script:ConfigFile -Raw -Encoding UTF8
            if ($content -and $content.Trim()) {
                return $content | ConvertFrom-Json
            }
        } catch {}
    }
    # バックアップファイル (.bak) からの自動自己修復
    $bakFile = $script:ConfigFile + ".bak"
    if (Test-Path $bakFile) {
        try {
            $bakContent = Get-Content -Path $bakFile -Raw -Encoding UTF8
            if ($bakContent -and $bakContent.Trim()) {
                $res = $bakContent | ConvertFrom-Json
                Copy-Item -Path $bakFile -Destination $script:ConfigFile -Force -ErrorAction SilentlyContinue
                return $res
            }
        } catch {}
    }
    return $null
}

# 実行基盤設定の読み込み
function Get-SavedEngineMode {
    $cfg = Get-SavedLauncherConfig
    if ($cfg -and $cfg.engine_mode -in @("Venv", "Wslc")) {
        return $cfg.engine_mode
    }
    return $null
}

# 演算デバイス設定の読み込み (デフォルト: CPU)
function Get-SavedDeviceMode {
    $cfg = Get-SavedLauncherConfig
    if ($cfg -and $cfg.device_mode -in @("Cpu", "Npu", "Gpu")) {
        return $cfg.device_mode
    }
    return "Cpu" # デフォルトは最も安全・軽量な CPU 起動
}

# ランチャー設定 (実行基盤 & 演算デバイス) のアトミック永続化保存
function Save-LauncherConfig {
    param(
        [string]$EngineMode = $script:CurrentEngineMode,
        [string]$DeviceMode = $script:CurrentDeviceMode
    )
    if ($script:IsInitializing) { return }
    try {
        $configDir = Join-Path $ProjectRoot "config"
        if (-not (Test-Path $configDir)) {
            New-Item -ItemType Directory -Path $configDir -Force | Out-Null
        }
        $existing = Get-SavedLauncherConfig
        $obj = [ordered]@{}
        if ($existing) {
            foreach ($prop in $existing.PSObject.Properties) {
                $obj[$prop.Name] = $prop.Value
            }
        }
        $obj["engine_mode"] = if ($EngineMode) { $EngineMode } else { "Venv" }
        $obj["device_mode"] = if ($DeviceMode) { $DeviceMode } else { "Cpu" }
        $json = $obj | ConvertTo-Json -Depth 4

        # 既存正常ファイルの .bak 作成
        if ((Test-Path $script:ConfigFile) -and (Get-Item $script:ConfigFile).Length -gt 0) {
            Copy-Item -Path $script:ConfigFile -Destination ($script:ConfigFile + ".bak") -Force -ErrorAction SilentlyContinue
        }

        # 一時ファイルへのアトミック書き込み
        $tmpFile = [System.IO.Path]::Combine($configDir, ".tmp_launcher_config_" + [System.Guid]::NewGuid().ToString("N") + ".json")
        [System.IO.File]::WriteAllText($tmpFile, $json, [System.Text.Encoding]::UTF8)
        Move-Item -Path $tmpFile -Destination $script:ConfigFile -Force
        Write-AppLog "ランチャー設定を保存しました: engine_mode=$($obj['engine_mode']), device_mode=$($obj['device_mode'])" "DEBUG"
    } catch {}
}

function Save-EngineMode {
    param([string]$Mode)
    Save-LauncherConfig -EngineMode $Mode
}

function Save-DeviceMode {
    param([string]$Mode)
    Save-LauncherConfig -DeviceMode $Mode
}

# 実行基盤の初期モード判定 (保存設定優先 & デフォルトは Python venv)
function Get-InitialEngineMode {
    $saved = Get-SavedEngineMode
    if ($saved) { return $saved }

    # 既定値: Python venv (ネイティブ実行 / 再起動不要・推奨)
    # ※ WSL Containers はユーザーが明示的にラジオボタンで切り替えた場合にのみ選択される
    return "Venv"
}

# 実行基盤に応じたアラートバナー状態更新関数
function Update-EngineBannerState {
    if ($script:CurrentEngineMode -eq "Venv") {
        # Python venv モード
        $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
        $hasVenv = (Test-Path $venvPython)

        if ($hasVenv) {
            if ($wslcAlertBanner) { $wslcAlertBanner.Visibility = "Collapsed" }
            if ($btnSetupEnv) { $btnSetupEnv.Visibility = "Collapsed" }
            $runtimeBadge.Text = "Python venv"
            $runtimeBadge.Foreground = $brushGreen
            return $true
        } else {
            if ($wslcAlertBanner) {
                $wslcAlertBanner.Visibility = "Visible"
                $wslcAlertTitle.Text = "⚠ Python 仮想環境 (.venv) が未構築です"
                $wslcAlertDesc.Text = "hayamimi の実行に必要な Python 仮想環境をワンクリックで自動構築できます (PC再起動不要)。"
                if ($btnBiosGuide) { $btnBiosGuide.Visibility = "Collapsed" }
                if ($btnUpdateWsl) {
                    $btnUpdateWsl.Content = "📥 Python 環境を自動構築"
                    $btnUpdateWsl.Visibility = "Visible"
                }
            }
            if ($btnSetupEnv) {
                # 重複防止のためセレクター行のボタンは完全非表示
                $btnSetupEnv.Visibility = "Collapsed"
            }
            $runtimeBadge.Text = "Python (未構築)"
            $runtimeBadge.Foreground = $brushOrange
            return $false
        }
    } else {
        # WSL Containers モード
        $isReady = Update-WslcBannerState
        if ($isReady) {
            if ($script:WslcBannerAction -eq "RebuildImage") {
                $runtimeBadge.Text = "WSL3 (要更新)"
                $runtimeBadge.Foreground = $brushOrange
            } elseif ($script:WslcBannerAction -eq "BuildImage") {
                $runtimeBadge.Text = "WSL3 (未構築)"
                $runtimeBadge.Foreground = $brushOrange
            } else {
                $runtimeBadge.Text = "WSL3 Native"
                $runtimeBadge.Foreground = $brushGreen
            }
        }
        if ($btnSetupEnv) { $btnSetupEnv.Visibility = "Collapsed" }
        return $isReady
    }
}

# 実行基盤モードの切り替え関数
function Set-EngineMode {
    param([string]$NewMode)
    $script:CurrentEngineMode = $NewMode
    Save-EngineMode -Mode $NewMode

    if ($NewMode -eq "Venv") {
        Write-AppLog "実行基盤を「Python venv (ネイティブ)」に切り替えました。" "INFO"
        if ($statusLabel) { $statusLabel.Text = "Python状態" }
        if ($btnStartText) { $btnStartText.Text = "アプリ起動 & Webを開く" }
        if ($btnRestartText) { $btnRestartText.Text = "アプリ再起動" }
        if ($btnStopText) { $btnStopText.Text = "アプリ終了 & 閉じる" }
        if ($btnRebuild) { $btnRebuild.Content = "🔄 依存パッケージ再導入" }
        if ($updateDescText) { $updateDescText.Text = "※ GitHubの最新コード取得と依存パッケージ更新を行えます。" }
    } else {
        Write-AppLog "実行基盤を「WSL Containers (WSL3)」に切り替えました。" "INFO"
        if ($statusLabel) { $statusLabel.Text = "コンテナ状態" }
        if ($btnStartText) { $btnStartText.Text = "コンテナ起動 & Webを開く" }
        if ($btnRestartText) { $btnRestartText.Text = "コンテナ再起動" }
        if ($btnStopText) { $btnStopText.Text = "コンテナ終了 & 閉じる" }
        if ($btnRebuild) { $btnRebuild.Content = "🔄 コンテナをリビルド" }
        if ($updateDescText) { $updateDescText.Text = "※ GitHubの最新コード取得とコンテナ更新を行えます。" }
    }

    # 稼働状態の反映
    $isRunning = Test-AppRunning
    if ($isRunning) {
        Set-UIState "稼働中 (8833 / 8766)" $brushGreen $false $true
    } else {
        Set-UIState "停止中" $brushGray $true $false
    }
    Update-EngineBannerState | Out-Null
}

# 推論デバイスモードの切り替え関数
function Set-DeviceMode {
    param([string]$NewMode)
    $script:CurrentDeviceMode = $NewMode
    Save-DeviceMode -Mode $NewMode
    Update-DeviceBadgeDisplay

    if ($NewMode -eq "Gpu") {
        Write-AppLog "推論設定を「🔥 GPU 起動 (実験的 / LoRA)」に切り替えました。※Whisper+LoRA高精度推論" "INFO"
    } elseif ($NewMode -eq "Npu") {
        Write-AppLog "推論設定を「⚡ NPU 起動 (実験的)」に切り替えました。※初回は準備に数分かかり、その間は CPU で動作します" "INFO"
    } else {
        Write-AppLog "推論設定を「⚙ CPU 起動」に切り替えました。" "INFO"
    }
}

# 推論デバイス切り替え時の安全ハンドラ (稼働中プロセス停止確認付き)
$script:IsSwitchingDevice = $false
function Invoke-DeviceModeSwitch {
    param(
        [string]$TargetMode,
        [System.Windows.Controls.RadioButton]$TargetRb,
        [System.Windows.Controls.RadioButton]$OtherRb
    )
    if ($script:IsSwitchingDevice) { return }
    if ($script:CurrentDeviceMode -eq $TargetMode) { return }

    if ($TargetMode -eq "Gpu") {
        $gpuReady = Ensure-GpuVenvReady
        if (-not $gpuReady) {
            $script:IsSwitchingDevice = $true
            if ($OtherRb) { $OtherRb.IsChecked = $true }
            $script:IsSwitchingDevice = $false
            return
        }
    }

    if (Test-AppRunning) {
        $curDevName = if ($script:CurrentDeviceMode -eq "Gpu") { "GPU 起動" } elseif ($script:CurrentDeviceMode -eq "Npu") { "NPU 起動" } else { "CPU 起動" }
        $targetDevName = if ($TargetMode -eq "Gpu") { "GPU 起動" } elseif ($TargetMode -eq "Npu") { "NPU 起動" } else { "CPU 起動" }
        $ask = Show-AppConfirm -Message "現在アプリが稼働中です。`r`n`r`n推論設定を「$targetDevName」に切り替えるには、現在のプロセスを再起動する必要があります。`r`n`r`n稼働中のプロセスを停止して切り替えますか？" -Title "推論設定の切り替え確認 - Hayamimi Live"
        if ($ask -eq [System.Windows.MessageBoxResult]::Yes) {
            $script:IsSwitchingDevice = $true
            if ($script:CurrentEngineMode -eq "Venv") {
                Stop-PythonVenvApp
            } else {
                if ($script:WslcCmd) {
                    try {
                        Start-Process $script:WslcCmd -ArgumentList "stop $ContainerName" -Wait -NoNewWindow
                        Start-Process $script:WslcCmd -ArgumentList "remove $ContainerName" -Wait -NoNewWindow
                    } catch {}
                }
            }
            Set-DeviceMode $TargetMode
            $script:IsSwitchingDevice = $false
        } else {
            # キャンセル時は元の選択に戻す
            $script:IsSwitchingDevice = $true
            $OtherRb.IsChecked = $true
            $script:IsSwitchingDevice = $false
            return
        }
    } else {
        Set-DeviceMode $TargetMode
    }
}

# 実行基盤切り替え時の安全ハンドラ (稼働中プロセス停止確認付き)
$script:IsSwitchingMode = $false
function Invoke-EngineModeSwitch {
    param(
        [string]$TargetMode,
        [System.Windows.Controls.RadioButton]$TargetRb,
        [System.Windows.Controls.RadioButton]$OtherRb
    )
    if ($script:IsSwitchingMode) { return }
    if ($script:CurrentEngineMode -eq $TargetMode) { return }

    if (Test-AppRunning) {
        $curModeName = if ($script:CurrentEngineMode -eq "Venv") { "Python venv" } else { "WSL Containers" }
        $targetModeName = if ($TargetMode -eq "Venv") { "Python venv" } else { "WSL Containers" }
        $ask = Show-AppConfirm -Message "現在 $curModeName が稼働中です。`r`n`r`n実行基盤を $targetModeName に切り替えるには、現在のプロセスを停止する必要があります。`r`n`r`n稼働中のプロセスを停止して切り替えますか？" -Title "実行基盤の切り替え確認 - Hayamimi Live"
        if ($ask -eq [System.Windows.MessageBoxResult]::Yes) {
            $script:IsSwitchingMode = $true
            if ($script:CurrentEngineMode -eq "Venv") {
                Stop-PythonVenvApp
            } else {
                if ($script:WslcCmd) {
                    try {
                        Start-Process $script:WslcCmd -ArgumentList "stop $ContainerName" -Wait -NoNewWindow
                        Start-Process $script:WslcCmd -ArgumentList "remove $ContainerName" -Wait -NoNewWindow
                    } catch {}
                }
            }
            Set-EngineMode $TargetMode
            $script:IsSwitchingMode = $false
        } else {
            # キャンセル時は元の選択に戻す
            $script:IsSwitchingMode = $true
            $OtherRb.IsChecked = $true
            $script:IsSwitchingMode = $false
            return
        }
    } else {
        Set-EngineMode $TargetMode
    }
}

# ファイル共有モード (ReadWrite) での安全なログ行読み取り関数 (ロック競合ゼロ)
function Read-FileSharedLines {
    param([string]$FilePath)
    $lines = @()
    if (-not (Test-Path $FilePath)) { return $lines }
    try {
        $fs = [System.IO.FileStream]::new($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $sr = [System.IO.StreamReader]::new($fs, [System.Text.Encoding]::UTF8)
        $content = $sr.ReadToEnd()
        $sr.Close()
        $fs.Close()
        if ($content) {
            $lines = $content -split "`r?`n"
        }
    } catch {}
    return $lines
}

# Python ログ更新関数 (logs/python.log から新着ログを差分読み取りして GUI コンソールに反映)
function Update-PythonLogFile {
    param([bool]$EchoToGui = $true)
    if (-not (Test-Path $script:PythonLogFile)) { return }
    try {
        $fileInfo = [System.IO.FileInfo]::new($script:PythonLogFile)
        $fileLen = $fileInfo.Length
        if ($fileLen -lt $script:LastPythonLogByteOffset) {
            # ログファイルが再作成された場合
            $script:LastPythonLogByteOffset = 0L
        }
        if ($fileLen -eq $script:LastPythonLogByteOffset) { return }

        $fs = [System.IO.FileStream]::new($script:PythonLogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        [void]$fs.Seek($script:LastPythonLogByteOffset, [System.IO.SeekOrigin]::Begin)
        $sr = [System.IO.StreamReader]::new($fs, [System.Text.Encoding]::UTF8)
        $newContent = $sr.ReadToEnd()
        $script:LastPythonLogByteOffset = $fs.Position
        $sr.Close()
        $fs.Close()

        if ($newContent -and $EchoToGui -and $logTextBox) {
            $lines = $newContent -split "`r?`n"
            $newLines = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $lines) {
                if ($item -and $item.Trim() -and $item -notmatch "^#") {
                    $newLines.Add("[Python] $($item.Trim())")
                }
            }
            if ($newLines.Count -gt 0) {
                Write-AppLogBatch -Messages $newLines -Level "PYTHON"
            }
        }
    } catch {}
}

# コンテナ稼働確認関数 (wslc inspect優先 & wslc list多言語フォールバック)
function Test-ContainerRunning {
    param([string]$TargetName = $ContainerName)
    if (-not $script:WslcCmd) { return $false }
    try {
        # 1. wslc inspect による高精度な生存判定 (JSON の "Running": true を直接判定)
        $pinfoInspect = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfoInspect.FileName = $script:WslcCmd
        $pinfoInspect.Arguments = "inspect $TargetName"
        $pinfoInspect.RedirectStandardOutput = $true
        $pinfoInspect.RedirectStandardError = $true
        $pinfoInspect.UseShellExecute = $false
        $pinfoInspect.CreateNoWindow = $true
        $procInspect = [System.Diagnostics.Process]::Start($pinfoInspect)
        $inspectOut = $procInspect.StandardOutput.ReadToEnd()
        $procInspect.WaitForExit(1500) | Out-Null

        if ($inspectOut) {
            if ($inspectOut -match '"Running"\s*:\s*true' -or $inspectOut -match '"Status"\s*:\s*"running"') {
                return $true
            }
        }

        # 2. wslc list によるフォールバック判定 (多言語・状態柔軟マッチング)
        $pinfoList = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfoList.FileName = $script:WslcCmd
        $pinfoList.Arguments = "list"
        $pinfoList.RedirectStandardOutput = $true
        $pinfoList.RedirectStandardError = $true
        $pinfoList.UseShellExecute = $false
        $pinfoList.CreateNoWindow = $true
        $procList = [System.Diagnostics.Process]::Start($pinfoList)
        $listOut = $procList.StandardOutput.ReadToEnd()
        $procList.WaitForExit(1500) | Out-Null

        if ($listOut) {
            $lines = $listOut -split "[\r\n]+"
            foreach ($line in $lines) {
                if ($line -match "\b$TargetName\b" -and ($line -match "running|Up|実行中|作成済み|created")) {
                    return $true
                }
            }
        }
    } catch {}
    return $false
}

# コンテナイメージ存在確認関数
function Test-HayamimiImageExists {
    if (-not $script:WslcCmd) { return $false }
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $script:WslcCmd
        $pinfo.Arguments = "images"
        $pinfo.RedirectStandardOutput = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $raw = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit()
        return ($raw -match "madpiero/hayamimi")
    } catch {
        return $false
    }
}

# コンテナのビルド元ソースコード・設定からフィンガープリント (version + 16桁SHA256) を算出
function Get-ContainerSourceFingerprint {
    param([string]$RootDir = $ProjectRoot)

    $ver = $null
    $verFile = Join-Path $RootDir "version.txt"
    if (Test-Path -LiteralPath $verFile -PathType Leaf) {
        try { $ver = (Get-Content -LiteralPath $verFile -Raw -Encoding UTF8).Trim() } catch {}
    }
    if (-not $ver) {
        $ver = $script:AppVersion
    }

    $candidates = [System.Collections.Generic.List[string]]::new()
    foreach ($rel in @("Dockerfile", "requirements.txt", "entrypoint.sh", "version.txt", "scripts\model_pins.json")) {
        $fp = Join-Path $RootDir $rel
        if (Test-Path -LiteralPath $fp -PathType Leaf) {
            $candidates.Add($fp)
        }
    }

    $scriptsRoot = Join-Path $RootDir "scripts"
    if (Test-Path -LiteralPath $scriptsRoot -PathType Container) {
        $allowedExt = @(".py", ".html", ".js", ".css")
        $scriptFiles = Get-ChildItem -LiteralPath $scriptsRoot -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
            ($_.Extension.ToLowerInvariant() -in $allowedExt) -and ($_.FullName -notmatch '[\\/]__pycache__([\\/]|$)')
        }
        foreach ($sf in $scriptFiles) {
            $candidates.Add($sf.FullName)
        }
    }

    $rootNormalized = $RootDir.TrimEnd('\', '/') + '\'
    $sortedItems = $candidates | Sort-Object -Unique | ForEach-Object {
        $full = $_
        $relPath = if ($full.StartsWith($rootNormalized, [System.StringComparison]::OrdinalIgnoreCase)) {
            $full.Substring($rootNormalized.Length)
        } else {
            [System.IO.Path]::GetFileName($full)
        }
        [PSCustomObject]@{
            Rel  = $relPath.Replace('\', '/')
            Full = $full
        }
    } | Sort-Object -Property Rel

    $hash16 = ""
    $inc = [System.Security.Cryptography.IncrementalHash]::CreateHash([System.Security.Cryptography.HashAlgorithmName]::SHA256)
    try {
        foreach ($item in $sortedItems) {
            $headerBytes = [System.Text.Encoding]::UTF8.GetBytes($item.Rel + "`n")
            $inc.AppendData($headerBytes)
            $contentBytes = [System.IO.File]::ReadAllBytes($item.Full)
            $inc.AppendData($contentBytes)
        }
        $digest = $inc.GetHashAndReset()
        $hash16 = ([System.BitConverter]::ToString($digest) -replace '-', '').Substring(0, 16)
    } finally {
        $inc.Dispose()
    }

    return [PSCustomObject]@{
        version = $ver
        hash    = $hash16
    }
}

# ビルド済みコンテナイメージの世代スタンプを読み取る
function Get-ContainerImageStamp {
    param([string]$StampPath = $script:ContainerStampFile)
    if (-not $StampPath -or -not (Test-Path -LiteralPath $StampPath -PathType Leaf)) {
        return $null
    }
    try {
        $raw = [System.IO.File]::ReadAllText($StampPath, [System.Text.Encoding]::UTF8)
        if ($raw -and $raw.Trim()) {
            return ($raw | ConvertFrom-Json)
        }
    } catch {}
    return $null
}

# ビルド成功時の世代スタンプを config\container_image_stamp.json へアトミック保存
function Write-ContainerImageStamp {
    param(
        $Fingerprint = $null,
        [string]$StampPath = $script:ContainerStampFile
    )
    try {
        if (-not $Fingerprint) {
            $Fingerprint = Get-ContainerSourceFingerprint
        }
        $dir = Split-Path -Parent $StampPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $obj = [ordered]@{
            version  = $Fingerprint.version
            hash     = $Fingerprint.hash
            built_at = (Get-Date).ToString("o")
            image    = $ImageName
        }
        $json = $obj | ConvertTo-Json -Depth 3
        $tmpFile = [System.IO.Path]::Combine($dir, ".tmp_container_stamp_" + [System.Guid]::NewGuid().ToString("N") + ".json")
        [System.IO.File]::WriteAllText($tmpFile, $json, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmpFile -Destination $StampPath -Force
    } catch {
        Write-AppLog "[コンテナ世代] スタンプ保存に失敗: $($_.Exception.Message)" "WARN"
    }
}

# コンテナイメージが現在のローカルコード・版数と一致しているか判定
function Test-ContainerImageUpToDate {
    $fp = Get-ContainerSourceFingerprint
    if (-not (Test-HayamimiImageExists)) {
        return [PSCustomObject]@{
            upToDate    = $false
            reason      = "no_image"
            currentVer  = $fp.version
            builtVer    = $null
            fingerprint = $fp
        }
    }
    $stamp = Get-ContainerImageStamp
    if (-not $stamp -or -not $stamp.hash) {
        return [PSCustomObject]@{
            upToDate    = $false
            reason      = "no_stamp"
            currentVer  = $fp.version
            builtVer    = if ($stamp -and $stamp.version) { [string]$stamp.version } else { $null }
            fingerprint = $fp
        }
    }
    if ([string]$stamp.version -ne [string]$fp.version) {
        return [PSCustomObject]@{
            upToDate    = $false
            reason      = "version_mismatch"
            currentVer  = $fp.version
            builtVer    = [string]$stamp.version
            fingerprint = $fp
        }
    }
    if ([string]$stamp.hash -ne [string]$fp.hash) {
        return [PSCustomObject]@{
            upToDate    = $false
            reason      = "source_changed"
            currentVer  = $fp.version
            builtVer    = [string]$stamp.version
            fingerprint = $fp
        }
    }
    return [PSCustomObject]@{
        upToDate    = $true
        reason      = "current"
        currentVer  = $fp.version
        builtVer    = [string]$stamp.version
        fingerprint = $fp
    }
}

$script:IgnoredPythonPids = [System.Collections.Generic.HashSet[int]]::new()

# Python プロセス稼働確認関数 (高速・配信中の WMI 負荷ゼロ設計)
function Test-PythonRunning {
    try {
        # 1. ランチャー自身が起動/捕捉したプロセスが生存中なら WMI 照会なしで即 True (0.01ms)
        if ($script:ProcPython) {
            try {
                if (-not $script:ProcPython.HasExited) {
                    return $true
                }
            } catch {}
            $script:ProcPython = $null
        }

        # 2. システム上の python プロセス一覧を取得し、未調査の新規 PID がある時だけ WMI を照会する
        #    (他ツールの常駐 python.exe が居る環境でも毎回の WMI 700ms スキャンを完全にゼロ化)
        $pyProcs = [System.Diagnostics.Process]::GetProcessesByName("python")
        if (-not $pyProcs -or $pyProcs.Length -eq 0) {
            $script:IgnoredPythonPids.Clear()
            return $false
        }

        $hasUncheckedPid = $false
        foreach ($pp in $pyProcs) {
            if (-not $script:IgnoredPythonPids.Contains($pp.Id)) {
                $hasUncheckedPid = $true
                break
            }
        }
        if (-not $hasUncheckedPid) {
            return $false
        }

        # 3. 新規 python PID 出現時のみ WQL フィルタで照会し、対象ならキャッシュ、無関係なら除外登録
        $allPyWmi = @(Get-CimInstance Win32_Process -Filter "Name = 'python.exe'" -ErrorAction SilentlyContinue)
        foreach ($wp in $allPyWmi) {
            $wpid = [int]$wp.ProcessId
            if ($wp.CommandLine -like "*realtime_transcribe.py*") {
                try {
                    $script:ProcPython = [System.Diagnostics.Process]::GetProcessById($wpid)
                } catch {}
                return $true
            } else {
                [void]$script:IgnoredPythonPids.Add($wpid)
            }
        }
        return $false
    } catch {
        return $false
    }
}

# 統合アプリアプリ稼働確認関数 (モード連動)
function Test-AppRunning {
    if ($script:CurrentEngineMode -eq "Venv") {
        return (Test-PythonRunning)
    } else {
        return (Test-ContainerRunning)
    }
}

# Python 仮想環境のバージョン取得関数
function Get-PythonVenvVersion {
    $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
    if (-not (Test-Path $venvPython)) { return $null }
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $venvPython
        $pinfo.Arguments = "-c `"import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')`""
        $pinfo.WorkingDirectory = $ProjectRoot
        $pinfo.RedirectStandardOutput = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $verStr = $proc.StandardOutput.ReadToEnd().Trim()
        $proc.WaitForExit(3000) | Out-Null
        if ($verStr -match '^\d+\.\d+') {
            return $verStr
        }
    } catch {}
    return $null
}

function Get-RequirementsHash {
    $reqFile = Join-Path $ProjectRoot "requirements.txt"
    if (-not (Test-Path $reqFile)) { return $null }
    try {
        $h = Get-FileHash -Path $reqFile -Algorithm SHA256 -ErrorAction Stop
        return $h.Hash.Substring(0, 16)
    } catch {
        return $null
    }
}

function Write-RequirementsHashMarker {
    $hash = Get-RequirementsHash
    $venvDir = Join-Path $ProjectRoot ".venv"
    if ($hash -and (Test-Path $venvDir)) {
        try {
            $marker = Join-Path $venvDir ".hayamimi_req_hash"
            [System.IO.File]::WriteAllText($marker, $hash, [System.Text.UTF8Encoding]::new($false))
        } catch {}
    }
}

function Get-GpuRequirementsHash {
    $req1 = Join-Path $ProjectRoot "requirements.txt"
    $req2 = Join-Path $ProjectRoot "requirements-gpu.txt"
    if (-not (Test-Path $req1) -or -not (Test-Path $req2)) { return $null }
    try {
        $h1 = (Get-FileHash -Path $req1 -Algorithm SHA256 -ErrorAction Stop).Hash.Substring(0, 16)
        $h2 = (Get-FileHash -Path $req2 -Algorithm SHA256 -ErrorAction Stop).Hash.Substring(0, 16)
        return "$h1-$h2"
    } catch {
        return $null
    }
}

function Write-GpuRequirementsHashMarker {
    $hash = Get-GpuRequirementsHash
    $gpuDir = Join-Path $ProjectRoot ".venv_gpu"
    if ($hash -and (Test-Path $gpuDir)) {
        try {
            $marker = Join-Path $gpuDir ".hayamimi_gpu_req_hash"
            [System.IO.File]::WriteAllText($marker, $hash, [System.Text.UTF8Encoding]::new($false))
        } catch {}
    }
}

function Ensure-PipAvailableInVenv {
    param([string]$PythonExe)
    if (-not $PythonExe -or -not (Test-Path -LiteralPath $PythonExe)) { return $false }
    try {
        & $PythonExe -B -m pip --version *> $null
        if ($LASTEXITCODE -eq 0) { return $true }
    } catch {}
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $PythonExe
        $pinfo.Arguments = "-B -m ensurepip --upgrade"
        $pinfo.WorkingDirectory = $ProjectRoot
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $pinfo.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        Wait-ProcessWithUiPump -Proc $proc -LogPrefix "[pip初期化]"
        return ($proc.ExitCode -eq 0)
    } catch {
        return $false
    }
}

# .venv の構造・依存パッケージ健全性を包括診断する (破損/コード入れ替え後の不整合検知)
function Get-PythonVenvHealth {
    $venvDir = Join-Path $ProjectRoot ".venv"
    $venvPython = Join-Path $venvDir "Scripts\python.exe"
    if (-not (Test-Path $venvPython)) {
        return @{ exists = $false; healthy = $false; needRecreate = $true; needSync = $false; forceReinstall = $false; missing = @(); version = $null; reason = "missing_python" }
    }

    # 0. SAC 有効環境では python.exe 起動前に署名を確認し、旧 uv 無署名残骸によるブロック警告を抑止して公式版へ再構築する
    if ((Test-IsSmartAppControlActive) -and -not (Test-IsTrustedSignedExecutable -FilePath $venvPython)) {
        return @{ exists = $true; healthy = $false; needRecreate = $true; needSync = $false; forceReinstall = $false; missing = @(); version = $null; reason = "unsigned_python_sac" }
    }

    # 1. pyvenv.cfg のベース Python パス切れチェック (別 PC からのコピー等)
    $pyvenvCfg = Join-Path $venvDir "pyvenv.cfg"
    if (Test-Path $pyvenvCfg) {
        try {
            $cfgLines = Get-Content -Path $pyvenvCfg -Encoding UTF8 -ErrorAction SilentlyContinue
            foreach ($line in $cfgLines) {
                if ($line -match '^\s*home\s*=\s*(.+)$') {
                    $baseHome = $matches[1].Trim()
                    if ($baseHome -and -not (Test-Path $baseHome)) {
                        return @{ exists = $true; healthy = $false; needRecreate = $true; needSync = $false; forceReinstall = $false; missing = @(); version = $null; reason = "broken_base_python" }
                    }
                    break
                }
            }
        } catch {}
    }

    # 2. 孤立した distutils-precedence.pth の自己掃除 (_distutils_hack 欠落による毎起動エラー抑止)
    $sitePkgs = Join-Path $venvDir "Lib\site-packages"
    $distPth = Join-Path $sitePkgs "distutils-precedence.pth"
    $distHack = Join-Path $sitePkgs "_distutils_hack"
    $hadBrokenDistPth = $false
    if ((Test-Path $distPth) -and -not (Test-Path $distHack)) {
        $hadBrokenDistPth = $true
        try { Remove-Item -LiteralPath $distPth -Force -ErrorAction SilentlyContinue } catch {}
    }

    # 3. 1回の Python 起動でバージョン + 必須パッケージ群を一括診断
    $probePy = "import sys, json, importlib; mods=['huggingface_hub','httpx','tokenizers','sherpa_onnx','onnxruntime','ctranslate2','sentencepiece','numpy','scipy','soundfile','psutil','imageio_ffmpeg','sudachipy']; missing=[];`nfor m in mods:`n    try: importlib.import_module(m)`n    except Exception: missing.append(m)`nprint(json.dumps({'version': f'{sys.version_info.major}.{sys.version_info.minor}', 'missing': missing}))"
    $probeJson = $null
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $venvPython
        $pinfo.Arguments = "-B -c `"$($probePy.Replace('"', '\"'))`""
        $pinfo.WorkingDirectory = $ProjectRoot
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $pinfo.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $outStr = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(15000) | Out-Null
        if ($proc.ExitCode -eq 0 -and $outStr) {
            $jsonLine = ($outStr -split "`r?`n" | Where-Object { $_.Trim().StartsWith("{") } | Select-Object -Last 1)
            if ($jsonLine) {
                $probeJson = $jsonLine | ConvertFrom-Json
            }
        }
    } catch {}

    if (-not $probeJson -or -not $probeJson.version) {
        return @{ exists = $true; healthy = $false; needRecreate = $true; needSync = $false; forceReinstall = $false; missing = @(); version = $null; reason = "python_exec_failed" }
    }

    $ver = "$($probeJson.version)"
    if ($ver -ne "3.14") {
        return @{ exists = $true; healthy = $false; needRecreate = $true; needSync = $false; forceReinstall = $false; missing = @(); version = $ver; reason = "wrong_python_version" }
    }

    $missingMods = @($probeJson.missing | Where-Object { $_ })
    if ($missingMods.Count -gt 0) {
        return @{ exists = $true; healthy = $false; needRecreate = $false; needSync = $true; forceReinstall = $true; missing = $missingMods; version = $ver; reason = "missing_modules" }
    }

    if ($hadBrokenDistPth) {
        return @{ exists = $true; healthy = $false; needRecreate = $false; needSync = $true; forceReinstall = $true; missing = @(); version = $ver; reason = "broken_site_packages" }
    }

    # 4. requirements.txt 変更検知 (コード更新・入れ替え後の依存差分追従)
    $reqHash = Get-RequirementsHash
    $markerFile = Join-Path $venvDir ".hayamimi_req_hash"
    if ($reqHash) {
        $savedHash = $null
        if (Test-Path $markerFile) {
            try { $savedHash = (Get-Content -Path $markerFile -Raw -Encoding UTF8 -ErrorAction SilentlyContinue).Trim() } catch {}
        }
        if ($savedHash -ne $reqHash) {
            return @{ exists = $true; healthy = $true; needRecreate = $false; needSync = $true; forceReinstall = $false; missing = @(); version = $ver; reason = "requirements_updated" }
        }
    }

    return @{ exists = $true; healthy = $true; needRecreate = $false; needSync = $false; forceReinstall = $false; missing = @(); version = $ver; reason = "ok" }
}

function Sync-PythonVenvRequirements {
    param([bool]$ForceReinstall = $false)

    $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
    $reqFile = Join-Path $ProjectRoot "requirements.txt"
    if (-not (Test-Path $venvPython) -or -not (Test-Path $reqFile)) { return $false }

    $uvCmd = Get-SafeUvCommand
    $syncOk = $false
    if ($uvCmd) {
        try {
            $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoPip.FileName = $uvCmd
            $reinstallFlag = if ($ForceReinstall) { "--reinstall " } else { "" }
            $pinfoPip.Arguments = "pip install ${reinstallFlag}-r `"$reqFile`" --python `"$venvPython`""
            $pinfoPip.WorkingDirectory = $ProjectRoot
            $pinfoPip.RedirectStandardOutput = $true
            $pinfoPip.RedirectStandardError = $true
            $pinfoPip.UseShellExecute = $false
            $pinfoPip.CreateNoWindow = $true
            $pinfoPip.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
            $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
            Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[環境修復]"
            if ($procPip.ExitCode -eq 0) { $syncOk = $true }
        } catch {
            Write-AppLog "uv による修復が制限されたため、標準 pip に切り替えます: $_" "WARN"
            $uvCmd = $null
        }
    }
    if (-not $syncOk) {
        try {
            Unblock-File -LiteralPath $venvPython -ErrorAction SilentlyContinue
            Ensure-PipAvailableInVenv -PythonExe $venvPython | Out-Null
            $pinfoPipSys = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoPipSys.FileName = $venvPython
            $forceFlag = if ($ForceReinstall) { "--force-reinstall " } else { "" }
            $pinfoPipSys.Arguments = "-B -m pip install ${forceFlag}-r `"$reqFile`""
            $pinfoPipSys.WorkingDirectory = $ProjectRoot
            $pinfoPipSys.RedirectStandardOutput = $true
            $pinfoPipSys.RedirectStandardError = $true
            $pinfoPipSys.UseShellExecute = $false
            $pinfoPipSys.CreateNoWindow = $true
            $pinfoPipSys.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
            $procPipSys = [System.Diagnostics.Process]::Start($pinfoPipSys)
            Wait-ProcessWithUiPump -Proc $procPipSys -LogPrefix "[環境修復]"
            if ($procPipSys.ExitCode -eq 0) { $syncOk = $true }
        } catch {
            Write-AppLog "pip による依存修復に失敗しました: $_" "WARN"
        }
    }
    if ($syncOk) {
        Unblock-ProjectFiles -RootDir $ProjectRoot
        Protect-VenvFiles
        Write-RequirementsHashMarker
    }
    return $syncOk
}

# Python 3.14 環境の最新性・健全性確認 & 自動修復関数
function Ensure-PythonVenvUpToDate {
    param([bool]$ForceRepair = $false)

    if ($script:IsRepairingVenv) { return $true }
    $script:IsRepairingVenv = $true
    try {
        $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
        if (-not (Test-Path $venvPython)) {
            return (Invoke-SetupPythonVenv)
        }

        $health = Get-PythonVenvHealth
        if ($health.needRecreate) {
            Write-AppLog "=========================================="
            if ($health.reason -eq "wrong_python_version") {
                Write-AppLog "【環境更新】旧バージョン (Python $($health.version)) の仮想環境を検出しました。" "WARN"
                Write-AppLog "hayamimi を最新の Python 3.14 実行環境へ自動アップグレードするため、仮想環境 (.venv) を再構築します..." "INFO"
                Set-UIState "Python 3.14更新中..." $brushOrange $false $false
            } else {
                Write-AppLog "【自己修復】Python 仮想環境 (.venv) の破損を検出しました (理由: $($health.reason))。" "WARN"
                Write-AppLog "仮想環境 (.venv) をクリーン再構築して復旧します..." "INFO"
                Set-UIState "Python環境修復中..." $brushOrange $false $false
            }
            return (Invoke-SetupPythonVenv -ForceRecreate $true)
        }

        if ($ForceRepair -or $health.needSync) {
            $doReinstall = ($ForceRepair -or $health.forceReinstall)
            Write-AppLog "=========================================="
            if ($health.missing -and $health.missing.Count -gt 0) {
                Write-AppLog "【自己修復】仮想環境 (.venv) で不足・破損パッケージを検出しました: $($health.missing -join ', ')" "WARN"
            } elseif ($health.reason -eq "requirements_updated") {
                Write-AppLog "【環境同期】コード更新に伴う依存パッケージ (requirements.txt) の同期を実行します..." "INFO"
            } else {
                Write-AppLog "【自己修復】仮想環境 (.venv) の依存パッケージを再同期します..." "WARN"
            }
            Set-UIState "依存パッケージ修復中..." $brushOrange $false $false

            $synced = Sync-PythonVenvRequirements -ForceReinstall $doReinstall
            if ($synced) {
                $recheck = Get-PythonVenvHealth
                if (-not $recheck.needRecreate -and (-not $recheck.missing -or $recheck.missing.Count -eq 0)) {
                    Write-AppLog "✔ 仮想環境 (.venv) の依存パッケージ修復が完了しました！" "INFO"
                    Set-UIState "停止中" $brushGray $true $false
                    return $true
                }
            }

            # 差分/再インストール修復でも直らない重度破損時は .venv を作り直す
            Write-AppLog "⚠ 差分修復で解消しなかったため、仮想環境 (.venv) をクリーン再構築します..." "WARN"
            return (Invoke-SetupPythonVenv -ForceRecreate $true)
        }

        return $true
    } finally {
        $script:IsRepairingVenv = $false
    }
}

# GPU 仮想環境 (.venv_gpu) 健全性診断関数
function Test-GpuVenvHealth {
    param([switch]$Silent)
    $gpuPy = Join-Path $ProjectRoot ".venv_gpu\Scripts\python.exe"
    if ((Test-Path $gpuPy) -and (Test-IsSmartAppControlActive) -and -not (Test-IsTrustedSignedExecutable -FilePath $gpuPy)) {
        return [PSCustomObject]@{
            status  = "unsigned_sac"
            ready   = $false
            message = "GPU仮想環境の Python が未署名ビルドのため、Smart App Control 対応の公式 Python 環境へ再構築が必要です。"
        }
    }
    $checkScript = Join-Path $ProjectRoot "scripts\check_gpu_env.py"
    $venvPy = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
    $pyRunner = if ((Test-Path $venvPy) -and (-not (Test-IsSmartAppControlActive) -or (Test-IsTrustedSignedExecutable -FilePath $venvPy))) {
        $venvPy
    } else {
        $foundSys = Find-SystemPythonForVenv -TargetVersions @("3.14") -RequireSigned (Test-IsSmartAppControlActive)
        if ($foundSys) { $foundSys } else { "python.exe" }
    }
    try {
        $jsonStr = & $pyRunner -B $checkScript 2>$null | Out-String
        if ($jsonStr) {
            return ($jsonStr | ConvertFrom-Json)
        }
    } catch {
        if (-not $Silent) {
            Write-AppLog "GPU環境診断実行エラー: $_" "WARN"
        }
    }
    return [PSCustomObject]@{
        status = "error"
        ready = $false
        message = "診断スクリプトの実行に失敗しました。"
    }
}

# 公式署名済みシステム Python 探索 & Winget 導入ヘルパー (SAC 環境での無署名 python-build-standalone 取得を防止)
function Test-IsUvManagedOrVenvPythonPath {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath)) { return $true }
    $norm = $FilePath.ToLowerInvariant()
    if ($norm -like "*\windowsapps\*") { return $true }
    if ($norm -like "*\uv\python\*") { return $true }
    if ($norm -match "\\(\.venv[^\\]*|venv)\\scripts\\python\.exe$") { return $true }
    return $false
}

function Get-PythonExecutableVersion {
    param([string]$PythonExe)
    if ([string]::IsNullOrWhiteSpace($PythonExe) -or -not (Test-Path -LiteralPath $PythonExe)) { return $null }
    try {
        $item = Get-Item -LiteralPath $PythonExe -ErrorAction Stop
        if ($item.Length -le 0) { return $null }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $null }
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $PythonExe
        $pinfo.Arguments = "-B -c `"import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')`""
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $pinfo.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $out = $proc.StandardOutput.ReadToEnd()
        $proc.WaitForExit(5000) | Out-Null
        if ($proc.ExitCode -eq 0 -and $out) {
            return $out.Trim()
        }
    } catch {}
    return $null
}

function Find-SystemPythonForVenv {
    param(
        [string[]]$TargetVersions = @("3.14"),
        [bool]$RequireSigned = $false
    )

    $candidates = New-Object System.Collections.Generic.List[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    $addCand = {
        param([string]$p)
        if ([string]::IsNullOrWhiteSpace($p)) { return }
        $trimmed = $p.Trim().Trim('"')
        if (-not $trimmed -or (Test-IsUvManagedOrVenvPythonPath -FilePath $trimmed)) { return }
        if ((Test-Path -LiteralPath $trimmed) -and $seen.Add($trimmed)) {
            $candidates.Add($trimmed)
        }
    }

    # 1. 公式 Python.org / Python Install Manager の標準パスを優先探索
    foreach ($v in $TargetVersions) {
        $nodot = $v.Replace(".", "")
        & $addCand "C:\Python$nodot\python.exe"
        if ($env:LOCALAPPDATA) {
            & $addCand (Join-Path $env:LOCALAPPDATA "Programs\Python\Python$nodot\python.exe")
            & $addCand (Join-Path $env:LOCALAPPDATA "Python\pythoncore-$v-64\python.exe")
        }
        if ($env:ProgramFiles) {
            & $addCand (Join-Path $env:ProgramFiles "Python$nodot\python.exe")
        }
    }

    # 2. py.exe ランチャー経由 (Astral/uv 管理版と WindowsApps を除外)
    try {
        $pyLauncher = (where.exe py.exe 2>$null | Select-Object -First 1)
        if ($pyLauncher) {
            $pyList = & $pyLauncher -0p 2>$null
            foreach ($line in $pyList) {
                if ($line -match '^\s*-V:(\S+)(?:\s+\*)?\s+(.+?python\.exe)\s*$') {
                    $tag = $matches[1]
                    $exePath = $matches[2].Trim()
                    if ($tag -like "Astral*") { continue }
                    & $addCand $exePath
                }
            }
        }
    } catch {}

    # 3. PATH 上の python.exe
    try {
        $whereList = where.exe python.exe 2>$null
        foreach ($w in $whereList) {
            & $addCand $w
        }
    } catch {}

    $unsignedFallback = $null
    foreach ($cand in $candidates) {
        $ver = Get-PythonExecutableVersion -PythonExe $cand
        if (-not $ver -or ($TargetVersions -notcontains $ver)) { continue }

        if (Test-IsTrustedSignedExecutable -FilePath $cand) {
            return $cand
        }
        if (-not $RequireSigned -and -not $unsignedFallback) {
            $unsignedFallback = $cand
        }
    }

    return $unsignedFallback
}

function Install-OfficialPythonWithWinget {
    param([string]$Version = "3.14")
    $winget = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
    if (-not $winget) {
        $waWinget = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\winget.exe"
        if (Test-Path $waWinget) { $winget = $waWinget }
    }
    if (-not $winget) { return $false }

    $pkgId = "Python.Python.$Version"
    Write-AppLog "公式署名済み Python $Version ($pkgId) を winget で導入しています..." "INFO"
    try {
        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $winget
        $pinfo.Arguments = "install --id $pkgId -e --source winget --accept-package-agreements --accept-source-agreements --silent"
        $pinfo.WorkingDirectory = $ProjectRoot
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($pinfo)
        Wait-ProcessWithUiPump -Proc $proc -LogPrefix "[Python導入]"
        return ($proc.ExitCode -eq 0)
    } catch {
        Write-AppLog "winget による Python $Version 導入に失敗しました: $($_.Exception.Message)" "WARN"
        return $false
    }
}

function New-PythonVirtualEnv {
    param(
        [string]$VenvDirName,
        [string[]]$TargetVersions,
        [string]$WingetVersion,
        [string]$LogPrefix = "[venv作成]",
        [string]$UvCmd = $null
    )

    $venvDir = Join-Path $ProjectRoot $VenvDirName
    $venvPython = Join-Path $venvDir "Scripts\python.exe"
    $sacActive = Test-IsSmartAppControlActive

    # 1. 公式システム Python を探索 (SAC 有効時は署名 Valid 必須)
    $sysPy = Find-SystemPythonForVenv -TargetVersions $TargetVersions -RequireSigned $sacActive
    if (-not $sysPy) {
        Write-AppLog "対象バージョンの公式 Python ($($TargetVersions -join ' / ')) が見つからないため、公式インストーラでの導入を試みます..." "INFO"
        Install-OfficialPythonWithWinget -Version $WingetVersion | Out-Null
        $sysPy = Find-SystemPythonForVenv -TargetVersions $TargetVersions -RequireSigned $sacActive
    }

    if ($sysPy) {
        Write-AppLog "公式システム Python を使用します: $sysPy" "INFO"
        $created = $false
        if ($UvCmd) {
            try {
                $pinfoVenv = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoVenv.FileName = $UvCmd
                # --python に公式システム Python の実パスを明示し、環境変数でも uv 独自バイナリ取得を完全禁止
                $pinfoVenv.Arguments = "venv `"$VenvDirName`" --python `"$sysPy`" --seed"
                $pinfoVenv.WorkingDirectory = $ProjectRoot
                $pinfoVenv.RedirectStandardOutput = $true
                $pinfoVenv.RedirectStandardError = $true
                $pinfoVenv.UseShellExecute = $false
                $pinfoVenv.CreateNoWindow = $true
                $pinfoVenv.Environment["UV_PYTHON_PREFERENCE"] = "only-system"
                $pinfoVenv.Environment["UV_PYTHON_DOWNLOADS"] = "never"
                $pinfoVenv.Environment["UV_NO_MANAGED_PYTHON"] = "1"
                $procVenv = [System.Diagnostics.Process]::Start($pinfoVenv)
                Wait-ProcessWithUiPump -Proc $procVenv -LogPrefix $LogPrefix
                if ($procVenv.ExitCode -eq 0 -and (Test-Path $venvPython)) {
                    $created = $true
                }
            } catch {
                Write-AppLog "uv による venv 作成が制限されたため、公式 Python 標準 venv に切り替えます: $_" "WARN"
            }
        }
        if (-not $created) {
            try {
                $pinfoSys = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoSys.FileName = $sysPy
                $pinfoSys.Arguments = "-B -m venv `"$VenvDirName`""
                $pinfoSys.WorkingDirectory = $ProjectRoot
                $pinfoSys.RedirectStandardOutput = $true
                $pinfoSys.RedirectStandardError = $true
                $pinfoSys.UseShellExecute = $false
                $pinfoSys.CreateNoWindow = $true
                $pinfoSys.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                $procSys = [System.Diagnostics.Process]::Start($pinfoSys)
                Wait-ProcessWithUiPump -Proc $procSys -LogPrefix $LogPrefix
                if ($procSys.ExitCode -eq 0 -and (Test-Path $venvPython)) {
                    $created = $true
                }
            } catch {
                Write-AppLog "Python による venv 作成エラー: $_" "ERROR"
            }
        }
        return $created
    }

    # 2. 公式 Python が見つからない場合:
    # SAC 有効時は無署名 python-build-standalone を使うとブロックされるため明示停止して案内する
    if ($sacActive) {
        Write-AppLog "Smart App Control (SAC) 有効環境では公式署名済み Python ($($TargetVersions -join ' / ')) が必要です。" "ERROR"
        Write-AppLog "無署名 Python (python-build-standalone) の自動ダウンロードはブロック回避のため無効化しました。" "ERROR"
        Write-AppLog "https://www.python.org/downloads/ または Microsoft Store から公式 Python $WingetVersion をインストール後に再試行してください。" "ERROR"
        return $false
    }

    # SAC 無効環境のみ uv 管理 Python へのフォールバックを許容
    if ($UvCmd) {
        Write-AppLog "システムに Python $WingetVersion が見つからないため、uv 管理 Python で作成します (SAC 無効環境)。" "WARN"
        try {
            $pinfoVenv = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoVenv.FileName = $UvCmd
            $pinfoVenv.Arguments = "venv `"$VenvDirName`" --python $WingetVersion --seed"
            $pinfoVenv.WorkingDirectory = $ProjectRoot
            $pinfoVenv.RedirectStandardOutput = $true
            $pinfoVenv.RedirectStandardError = $true
            $pinfoVenv.UseShellExecute = $false
            $pinfoVenv.CreateNoWindow = $true
            $procVenv = [System.Diagnostics.Process]::Start($pinfoVenv)
            Wait-ProcessWithUiPump -Proc $procVenv -LogPrefix $LogPrefix
            if ($procVenv.ExitCode -eq 0 -and (Test-Path $venvPython)) {
                return $true
            }
        } catch {}
    }

    return $false
}

# GPU (CUDA) 仮想環境 (.venv_gpu) 自動構築 & 自己修復関数
function Invoke-SetupGpuVenv {
    param([bool]$ForceRecreate = $false)

    Write-AppLog "==========================================" "INFO"
    Write-AppLog "GPU (NVIDIA CUDA) 仮想環境 (.venv_gpu) のセットアップを開始します..." "INFO"
    Set-UIState "GPU環境構築中..." $brushOrange $false $false
    if ($initProgressBar) { $initProgressBar.Visibility = "Visible" }

    $gpuVenvDir = Join-Path $ProjectRoot ".venv_gpu"
    $gpuVenvPython = Join-Path $gpuVenvDir "Scripts\python.exe"

    # 既存の .venv_gpu の署名 (SAC 有効時) および Python バージョンを確認し、不適合な場合は自動クリーンアップ
    # ※ 新規・再構築は Python 3.14 に統一するが、導入済みの健全な 3.12 / 3.13 環境は数GBの再DLを強いずに温存し、3.11 以下のみ再構築する
    if (Test-Path $gpuVenvPython) {
        if ((Test-IsSmartAppControlActive) -and -not (Test-IsTrustedSignedExecutable -FilePath $gpuVenvPython)) {
            Write-AppLog "⚠️ 既存の GPU 仮想環境 (.venv_gpu) は未署名 Python ベースのため、Smart App Control 対応の公式 Python 3.14 で再構築します。" "WARN"
            $ForceRecreate = $true
        } else {
            $existingVer = Get-PythonExecutableVersion -PythonExe $gpuVenvPython
            if ($existingVer -and ($existingVer -notin @("3.12", "3.13", "3.14"))) {
                Write-AppLog "⚠️ 既存の GPU 仮想環境 (.venv_gpu) はサポート終了バージョン (Python $existingVer) です。統一環境の Python 3.14 で再構築します。" "WARN"
                $ForceRecreate = $true
            }
        }
    }

    if ($ForceRecreate -and (Test-Path $gpuVenvDir)) {
        Write-AppLog "既存の不整合な GPU 仮想環境 (.venv_gpu) をクリーンアップしています..." "INFO"
        try {
            Remove-Item -Path $gpuVenvDir -Recurse -Force -ErrorAction Stop
        } catch {
            Write-AppLog "GPU 仮想環境フォルダの削除警告: $_" "WARN"
        }
    }

    $uvCmd = Get-SafeUvCommand

    if ($ForceRecreate -or -not (Test-Path $gpuVenvPython)) {
        Write-AppLog "GPU 仮想環境 (.venv_gpu) を作成しています (Python 3.14)..." "INFO"
        $created = New-PythonVirtualEnv -VenvDirName ".venv_gpu" -TargetVersions @("3.14") -WingetVersion "3.14" -LogPrefix "[GPU-venv作成]" -UvCmd $uvCmd
        if (-not $created) {
            Write-AppLog "GPU 仮想環境 (.venv_gpu) の作成に失敗しました。" "ERROR"
            Set-UIState "GPU環境構築失敗" $brushRed $true $false
            if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
            return $false
        }
        Write-AppLog "✔ GPU 仮想環境 (.venv_gpu) を作成しました。" "INFO"
    }

    $reqFile = Join-Path $ProjectRoot "requirements-gpu.txt"
    Write-AppLog "GPU依存パッケージ (PyTorch cu128, faster-whisper, peft等) をインストール中 (数分)..." "INFO"

    $installed = $false
    if ($uvCmd) {
        try {
            $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoPip.FileName = $uvCmd
            $pinfoPip.Arguments = "pip install --extra-index-url https://download.pytorch.org/whl/cu128 --index-strategy unsafe-best-match -r `"$reqFile`" --python `"$gpuVenvPython`""
            $pinfoPip.WorkingDirectory = $ProjectRoot
            $pinfoPip.RedirectStandardOutput = $true
            $pinfoPip.RedirectStandardError = $true
            $pinfoPip.UseShellExecute = $false
            $pinfoPip.CreateNoWindow = $true
            $pinfoPip.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
            $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
            Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[GPU-pip導入]"
            if ($procPip.ExitCode -eq 0) { $installed = $true }
        } catch {
            $uvCmd = $null
        }
    }

    if (-not $installed -and (Test-Path $gpuVenvPython)) {
        try {
            Unblock-File -LiteralPath $gpuVenvPython -ErrorAction SilentlyContinue
            Ensure-PipAvailableInVenv -PythonExe $gpuVenvPython | Out-Null
            $pinfoPipSys = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoPipSys.FileName = $gpuVenvPython
            $pinfoPipSys.Arguments = "-B -m pip install --extra-index-url https://download.pytorch.org/whl/cu128 -r `"$reqFile`""
            $pinfoPipSys.WorkingDirectory = $ProjectRoot
            $pinfoPipSys.RedirectStandardOutput = $true
            $pinfoPipSys.RedirectStandardError = $true
            $pinfoPipSys.UseShellExecute = $false
            $pinfoPipSys.CreateNoWindow = $true
            $pinfoPipSys.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
            $procPipSys = [System.Diagnostics.Process]::Start($pinfoPipSys)
            Wait-ProcessWithUiPump -Proc $procPipSys -LogPrefix "[GPU-pip導入]"
            if ($procPipSys.ExitCode -eq 0) { $installed = $true }
        } catch {}
    }

    if (-not $installed) {
        Write-AppLog "GPU 依存パッケージのインストールに失敗しました。" "ERROR"
        Set-UIState "GPUパッケージ導入失敗" $brushRed $true $false
        if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
        return $false
    }

    $checkScript = Join-Path $ProjectRoot "scripts\check_gpu_env.py"
    try {
        & "$gpuVenvPython" -B "$checkScript" --write-marker 2>$null | Out-Null
    } catch {}
    Write-GpuRequirementsHashMarker

    Unblock-ProjectFiles -RootDir $ProjectRoot
    Protect-VenvFiles -IncludeGpu
    Write-AppLog "✔ GPU (CUDA) 仮想環境のセットアップがすべて完了しました！" "INFO"
    Write-AppLog "==========================================" "INFO"
    Set-UIState "停止中" $brushGray $true $false
    if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
    return $true
}

# GPU 環境の準備確認 & 誘導関数
function Ensure-GpuVenvReady {
    $diag = Test-GpuVenvHealth -Silent
    if ($diag.ready -eq $true) {
        # 導入済みの正常な .venv_gpu に対しても requirements 更新時は再構築せず軽量パッケージのみ差分同期する
        $curGpuHash = Get-GpuRequirementsHash
        $gpuDir = Join-Path $ProjectRoot ".venv_gpu"
        $gpuMarker = Join-Path $gpuDir ".hayamimi_gpu_req_hash"
        if ($curGpuHash -and (Test-Path $gpuDir)) {
            $savedGpuHash = $null
            if (Test-Path $gpuMarker) {
                try { $savedGpuHash = (Get-Content -LiteralPath $gpuMarker -Raw -Encoding UTF8 -ErrorAction SilentlyContinue).Trim() } catch {}
            }
            if ($savedGpuHash -ne $curGpuHash) {
                Write-AppLog "【GPU環境同期】コード更新に伴う GPU 仮想環境 (.venv_gpu) の依存パッケージ差分を同期します..." "INFO"
                Invoke-SetupGpuVenv -ForceRecreate $false | Out-Null
            }
        }
        return $true
    }

    Write-AppLog "==========================================" "INFO"
    Write-AppLog "【GPU環境チェック】$($diag.message)" "INFO"

    $title = "GPU (CUDA) 環境のセットアップ - Hayamimi Live"
    $msg = ""
    if ($diag.status -eq "not_installed") {
        $msg = "🔥 GPU (CUDA) 起動を利用するには、専用のGPU仮想環境 (.venv_gpu) のセットアップが必要です。`r`n`r`n・PyTorch (CUDA 12.8)、Faster-Whisper、PEFT (LoRA) を導入します。`r`n・所要時間: 約 1〜3 分（回線速度による）`r`n`r`n今すぐセットアップを開始しますか？"
    } elseif ($diag.status -eq "incompatible_directml") {
        $msg = "⚠️ 旧バージョン (v2.0.0 以前) の DirectML 環境が残留しているため、最新の CUDA 環境に再構築（自己修復）が必要です。`r`n`r`n今すぐ自動再構築を実行しますか？"
    } elseif ($diag.status -eq "incompatible_python") {
        $msg = "⚠️ GPU仮想環境の Python バージョンが旧構成です。`r`n`r`n統一環境の Python 3.14 へ自動再構築しますか？"
    } elseif ($diag.status -eq "incomplete") {
        $msg = "⚠️ GPU環境に不足パッケージが検出されました: $($diag.message)`r`n`r`n差分パッケージを高速インストール（約10〜30秒）して修復しますか？"
    } elseif ($diag.status -eq "outdated_torch") {
        $msg = "⚠️ $($diag.message)`r`n`r`nPyTorch を更新しますか？ (約 3GB のダウンロードが発生します)"
    } elseif ($diag.status -eq "unsigned_sac") {
        $msg = "⚠️ $($diag.message)`r`n`r`n今すぐ公式署名済み Python 3.14 環境へ自動再構築しますか？"
    } elseif ($diag.status -eq "no_cuda") {
        $msg = "⚠️ GPU環境で CUDA が利用できません: $($diag.message)`r`n`r`nCUDA 12.8 対応環境へ自動再構築しますか？"
    } else {
        $msg = "⚠️ GPU環境に不整合または不足パッケージが検出されました: $($diag.message)`r`n`r`nGPU環境を修復・再セットアップしますか？"
    }

    $ans = Show-AppConfirm -Message $msg -Title $title
    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
        $force = ($diag.status -eq "incompatible_directml" -or $diag.status -eq "incompatible_python" -or $diag.status -eq "unsigned_sac" -or $diag.status -eq "error" -or $diag.status -eq "no_cuda")
        $setupRes = Invoke-SetupGpuVenv -ForceRecreate $force
        return $setupRes
    }
    return $false
}

# Python 仮想環境 (.venv) セットアップ関数 (ネイティブ実行用)
function Invoke-SetupPythonVenv {
    param([bool]$ForceRecreate = $false)

    Write-AppLog "=========================================="
    Write-AppLog "Python venv (ネイティブ実行環境) のセットアップを開始します..." "INFO"
    Set-UIState "Python環境構築中..." $brushOrange $false $false
    if ($initProgressBar) { $initProgressBar.Visibility = "Visible" }

    # 1. uv の準備 (スマートアプリコントロール SAC 対応 & 自動フォールバック付き)
    $uvCmd = Get-SafeUvCommand
    $localUvDir = Join-Path $ProjectRoot "tools\uv"
    $localUvExe = Join-Path $localUvDir "uv.exe"

    # SAC 有効環境では未署名 uv.exe のダウンロード自体をスキップし、ブロックポップアップを抑止する
    if (-not $uvCmd -and -not $script:UvBlockedBySac -and -not (Test-IsSmartAppControlActive)) {
        Write-AppLog "高速パッケージツール (uv) を取得中 (GitHub Releases)..." "INFO"
        try {
            if (-not (Test-Path $localUvDir)) {
                New-Item -ItemType Directory -Path $localUvDir -Force | Out-Null
            }
            $uvZip = Join-Path $env:TEMP "uv-windows-x64.zip"
            $uvUrl = "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-pc-windows-msvc.zip"
            
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
            
            # WebClient による非同期ダウンロード & UIメッセージループ維持
            $wc = [System.Net.WebClient]::new()
            $wc.DownloadFileAsync([Uri]$uvUrl, $uvZip)
            while ($wc.IsBusy) {
                try {
                    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Background)
                } catch {}
                Start-Sleep -Milliseconds 40
            }
            $wc.Dispose()
            
            try { Unblock-File -LiteralPath $uvZip -ErrorAction SilentlyContinue } catch {}
            Expand-Archive -Path $uvZip -DestinationPath $localUvDir -Force
            Remove-Item -Path $uvZip -Force -ErrorAction SilentlyContinue

            if (Test-Path $localUvExe) {
                try { Unblock-File -LiteralPath $localUvExe -ErrorAction SilentlyContinue } catch {}
                $uvCmd = Get-SafeUvCommand
                if ($uvCmd) {
                    Write-AppLog "✔ uv ツールの配置が完了しました: $uvCmd" "INFO"
                }
            }
        } catch {
            Write-AppLog "uv のダウンロードに失敗しました (標準 Python pip を使用します): $_" "WARN"
        }
    } elseif (-not $uvCmd -and (Test-IsSmartAppControlActive)) {
        Write-AppLog "Smart App Control 有効環境のため未署名 uv.exe の取得をスキップし、公式 Python (pip) を使用します。" "INFO"
    }

    # 2. 仮想環境 .venv の作成 (公式署名済みシステム Python 3.14 を優先・無署名スタンドアロン取得を抑止)
    $venvDir = Join-Path $ProjectRoot ".venv"
    $venvPython = Join-Path $venvDir "Scripts\python.exe"

    if (-not $ForceRecreate -and (Test-Path $venvPython)) {
        if ((Test-IsSmartAppControlActive) -and -not (Test-IsTrustedSignedExecutable -FilePath $venvPython)) {
            Write-AppLog "⚠️ 既存の仮想環境 (.venv) は未署名 Python ベースのため、Smart App Control 対応の公式 Python 3.14 で再構築します。" "WARN"
            $ForceRecreate = $true
        } else {
            $existingCpuVer = Get-PythonExecutableVersion -PythonExe $venvPython
            if ($existingCpuVer -and $existingCpuVer -ne "3.14") {
                Write-AppLog "⚠️ 既存の仮想環境 (.venv) は旧バージョン (Python $existingCpuVer) のため、Python 3.14 で再構築します。" "WARN"
                $ForceRecreate = $true
            }
        }
    }

    if ($ForceRecreate -and (Test-Path $venvDir)) {
        Write-AppLog "既存の仮想環境 (.venv) をクリーンアップしています..." "INFO"
        try {
            Remove-Item -Path $venvDir -Recurse -Force -ErrorAction Stop
        } catch {
            Write-AppLog "仮想環境フォルダの削除警告: $_" "WARN"
        }
    }

    if ($ForceRecreate -or -not (Test-Path $venvPython)) {
        Write-AppLog "Python 3.14 仮想環境 (.venv) を作成しています..." "INFO"
        $venvCreated = New-PythonVirtualEnv -VenvDirName ".venv" -TargetVersions @("3.14") -WingetVersion "3.14" -LogPrefix "[venv作成]" -UvCmd $uvCmd
        if (-not $venvCreated) {
            Write-AppLog "Python 仮想環境の作成に失敗しました。" "ERROR"
            Set-UIState "セットアップ失敗" $brushRed $true $false
            if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
            return $false
        }
        Write-AppLog "✔ Python 3.14 仮想環境 (.venv) を作成しました。" "INFO"
    }

    # 3. 依存ライブラリのインストール
    Write-AppLog "依存パッケージ (requirements.txt) をインストールしています (十数秒)..." "INFO"
    $reqFile = Join-Path $ProjectRoot "requirements.txt"
    if (Test-Path $reqFile) {
        $installSuccess = $false
        if ($uvCmd) {
            try {
                $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoPip.FileName = $uvCmd
                $pinfoPip.Arguments = "pip install -r `"$reqFile`" --python `"$venvPython`""
                $pinfoPip.WorkingDirectory = $ProjectRoot
                $pinfoPip.RedirectStandardOutput = $true
                $pinfoPip.RedirectStandardError = $true
                $pinfoPip.UseShellExecute = $false
                $pinfoPip.CreateNoWindow = $true
                $pinfoPip.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
                Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[pip導入]"
                if ($procPip.ExitCode -eq 0) { $installSuccess = $true }
            } catch {
                Write-AppLog "uv pip がブロックされたため、標準 pip にフォールバックします: $_" "WARN"
                $uvCmd = $null
            }
        }
        if (-not $installSuccess -and (Test-Path $venvPython)) {
            try {
                Unblock-File -LiteralPath $venvPython -ErrorAction SilentlyContinue
                Ensure-PipAvailableInVenv -PythonExe $venvPython | Out-Null
                $pinfoPipSys = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoPipSys.FileName = $venvPython
                $pinfoPipSys.Arguments = "-B -m pip install -r `"$reqFile`""
                $pinfoPipSys.WorkingDirectory = $ProjectRoot
                $pinfoPipSys.RedirectStandardOutput = $true
                $pinfoPipSys.RedirectStandardError = $true
                $pinfoPipSys.UseShellExecute = $false
                $pinfoPipSys.CreateNoWindow = $true
                $pinfoPipSys.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                $procPipSys = [System.Diagnostics.Process]::Start($pinfoPipSys)
                Wait-ProcessWithUiPump -Proc $procPipSys -LogPrefix "[pip導入]"
                if ($procPipSys.ExitCode -eq 0) { $installSuccess = $true }
            } catch {
                Write-AppLog "pip の起動に失敗しました: $_" "ERROR"
            }
        }

        if (-not $installSuccess) {
            Write-AppLog "パッケージのインストールに失敗しました。" "ERROR"
            Set-UIState "インストール失敗" $brushRed $true $false
            if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
            return $false
        }
        Unblock-ProjectFiles -RootDir $ProjectRoot
        Protect-VenvFiles
        Write-RequirementsHashMarker
        Write-AppLog "✔ 依存パッケージのインストールが完了しました！" "INFO"
    }

    # 4. AIモデルの実体検証 & セルフヒーリング
    Ensure-ModelsIntegrity -SkipVenvRepair $true | Out-Null

    Write-AppLog "✔ Python venv 環境のセットアップがすべて完了しました！" "INFO"
    Write-AppLog "=========================================="
    Set-UIState "停止中" $brushGray $true $false
    if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
    Update-EngineBannerState | Out-Null
    return $true
}

# Python venv アプリの起動処理
function Start-PythonVenvApp {
    # 仮想環境の存在および Python 3.14 への整合性確認 (3.11 環境は自動再構築)
    $isOk = Ensure-PythonVenvUpToDate
    if (-not $isOk) {
        Write-AppLog "Python 仮想環境の準備に失敗したため起動を中止しました。" "ERROR"
        Set-UIState "セットアップ失敗" $brushRed $true $false
        return
    }

    $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
    if (-not (Test-Path $venvPython)) {
        Write-AppLog "Python 仮想環境 (.venv) が見つかりません。先にセットアップを行ってください。" "WARN"
        return
    }

    # GPU 起動時の仮想環境 (.venv_gpu) 健全性チェック & 自己修復
    if ($script:CurrentDeviceMode -eq "Gpu" -and $script:HasNvidiaGpu) {
        $gpuOk = Ensure-GpuVenvReady
        if (-not $gpuOk) {
            Write-AppLog "⚠ GPU 環境の準備が完了していないため、安全な CPU 起動モードにフォールバックします。" "WARN"
            $script:CurrentDeviceMode = "Cpu"
            if ($rbDeviceCpu) { $rbDeviceCpu.IsChecked = $true }
            Set-DeviceMode "Cpu"
        }
    }

    # NPU 起動時の依存パッケージ整合性チェック & 自動補完 (過去ユーザーのシームレスアップデート対応)
    if ($script:CurrentDeviceMode -eq "Npu" -and $script:HasNpu) {
        $hasOpenVino = & "$venvPython" -B -c "import openvino" 2>$null; $?
        if (-not $hasOpenVino) {
            Write-AppLog "==========================================" "INFO"
            Write-AppLog "【NPU初回準備】NPU推論に必要な OpenVINO ライブラリを自動配備しています (数秒で完了します)..." "INFO"
            Set-UIState "NPU準備中..." $brushOrange $false $false
            if ($initProgressBar) { $initProgressBar.Visibility = "Visible" }

            $uvCmd = Get-SafeUvCommand
            $installed = $false
            if ($uvCmd) {
                try {
                    $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
                    $pinfoPip.FileName = $uvCmd
                    $pinfoPip.Arguments = "pip install --python `"$venvPython`" openvino>=2026.0.0"
                    $pinfoPip.WorkingDirectory = $ProjectRoot
                    $pinfoPip.RedirectStandardOutput = $true
                    $pinfoPip.RedirectStandardError = $true
                    $pinfoPip.UseShellExecute = $false
                    $pinfoPip.CreateNoWindow = $true
                    $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
                    Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[NPU導入]"
                    if ($procPip.ExitCode -eq 0) { $installed = $true }
                } catch {}
            }
            if (-not $installed) {
                try {
                    $pinfoPipSys = [System.Diagnostics.ProcessStartInfo]::new()
                    $pinfoPipSys.FileName = $venvPython
                    $pinfoPipSys.Arguments = "-m pip install openvino>=2026.0.0"
                    $pinfoPipSys.WorkingDirectory = $ProjectRoot
                    $pinfoPipSys.RedirectStandardOutput = $true
                    $pinfoPipSys.RedirectStandardError = $true
                    $pinfoPipSys.UseShellExecute = $false
                    $pinfoPipSys.CreateNoWindow = $true
                    $procPipSys = [System.Diagnostics.Process]::Start($pinfoPipSys)
                    Wait-ProcessWithUiPump -Proc $procPipSys -LogPrefix "[NPU導入]"
                    if ($procPipSys.ExitCode -eq 0) { $installed = $true }
                } catch {}
            }
            if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
            if ($installed) {
                Write-AppLog "✔ OpenVINO の自動導入が完了しました！NPU 起動を続行します。" "INFO"
            } else {
                Write-AppLog "⚠ OpenVINO の導入に失敗したため、安全な CPU 起動モードにフォールバックします。" "WARN"
                $script:CurrentDeviceMode = "Cpu"
                if ($rbDeviceCpu) { $rbDeviceCpu.IsChecked = $true }
            }
        }
    }

    # 必須モデル存在事前チェック & セルフヒーリング
    $hasModels = Ensure-ModelsIntegrity
    if (-not $hasModels) {
        Set-UIState "モデル取得失敗" $brushRed $true $false
        return
    }

    # 既存プロセス停止確認
    Stop-PythonVenvApp -Silent $true

    # ポート競合事前チェック
    if (Test-PortInUse 8833) {
        Write-AppLog "【警告】HTTPポート 8833 が既に使用されています。既存プロセスまたはコンテナが稼働していないか確認してください。" "WARN"
        $askPort = Show-AppConfirm -Message "HTTPポート 8833 が別プロセスで使用されています。`r`n`r`nポート競合により起動に失敗する可能性があります。そのまま起動を試みますか？" -Title "ポート競合の確認 - hayamimi"
        if ($askPort -ne [System.Windows.MessageBoxResult]::Yes) {
            Set-UIState "停止中" $brushGray $true $false
            return
        }
    }

    Set-UIState "起動中..." $brushOrange $false $false
    if ($initProgressBar) { $initProgressBar.Visibility = "Visible" }
    Write-AppLog "=========================================="
    Write-AppLog "Python venv モードで hayamimi を起動しています..." "INFO"

    # ログファイルの初期化
    if (Test-Path $script:PythonLogFile) {
        Remove-Item -Path $script:PythonLogFile -Force -ErrorAction SilentlyContinue
    }
    $utf8Bom = [byte[]]@(0xEF, 0xBB, 0xBF)
    [System.IO.File]::WriteAllBytes($script:PythonLogFile, $utf8Bom)
    [System.IO.File]::AppendAllText($script:PythonLogFile, "# hayamimi python log`r`n", [System.Text.UTF8Encoding]::new($false))
    $script:LastPythonLogLineCount = 0
    $script:LastPythonLogByteOffset = 0L
    # 4-class 句読点モデル (models/punct-ja-4class-permissive) の存在確認 & 初回自動ダウンロード (約40MB)
    $punct4Dir = Join-Path $ProjectRoot "models\punct-ja-4class-permissive"
    $punct4Onnx = Join-Path $punct4Dir "punct_4class.onnx"
    $punct4Tok = Join-Path $punct4Dir "hf\tokenizer.json"
    if (-not (Test-Path $punct4Onnx) -or -not (Test-Path $punct4Tok)) {
        Write-AppLog "4-class 句読点モデルを準備しています (約40MB)..." "INFO"
        $dlScript = Join-Path $ProjectRoot "scripts\download_models.py"
        if (Test-Path $dlScript) {
            $pinfoDl = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoDl.FileName = $venvPython
            $pinfoDl.Arguments = "-B `"$dlScript`" --minimal --punct-4class"
            $pinfoDl.WorkingDirectory = $ProjectRoot
            $pinfoDl.RedirectStandardOutput = $true
            $pinfoDl.RedirectStandardError = $true
            $pinfoDl.UseShellExecute = $false
            $pinfoDl.CreateNoWindow = $true
            $pinfoDl.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
            $procDl = [System.Diagnostics.Process]::Start($pinfoDl)
            Wait-ProcessWithUiPump -Proc $procDl -LogPrefix "[4class句読点取得]"
            Protect-ModelFiles
        }
    }

    $transScript = Join-Path $ProjectRoot "scripts\realtime_transcribe.py"
    $venvDir = Split-Path $venvPython
    $venvScripts = Join-Path $venvDir "Scripts"

    # 推論デバイス & ASR エンジン設定
    $engineArg = "--engine reazonspeech"
    $devEnv = "cpu"

    if ($script:CurrentDeviceMode -eq "Gpu" -and $script:HasNvidiaGpu) {
        $devEnv = "gpu"
        $engineArg = "--engine whisper_cuda"
        $deviceOptArg = "--device gpu"
        $gpuPython = Join-Path $ProjectRoot ".venv_gpu\Scripts\python.exe"
        if (Test-Path $gpuPython) {
            $venvPython = $gpuPython
            $venvDir = Split-Path (Split-Path $venvPython)
            $venvScripts = Join-Path $venvDir "Scripts"
        }
        Write-AppLog "推論デバイス: GPU (CUDA) 起動 (Whisper+LoRA / 高精度)" "INFO"

        # GPU モード時: 声紋モデル (models/campplus_sv.onnx) の存在確認 & 自動ダウンロード (約25MB)
        $camModel = Join-Path $ProjectRoot "models\campplus_sv.onnx"
        if (-not (Test-Path $camModel) -or (Get-Item $camModel -ErrorAction SilentlyContinue).Length -lt 1000000) {
            Write-AppLog "CAM++ 話者声紋モデルを準備しています (約25MB)..." "INFO"
            $dlScript = Join-Path $ProjectRoot "scripts\download_models.py"
            if (Test-Path $dlScript) {
                $pinfoDl = [System.Diagnostics.ProcessStartInfo]::new()
                $pinfoDl.FileName = $venvPython
                $pinfoDl.Arguments = "-B `"$dlScript`" --minimal --campplus"
                $pinfoDl.WorkingDirectory = $ProjectRoot
                $pinfoDl.RedirectStandardOutput = $true
                $pinfoDl.RedirectStandardError = $true
                $pinfoDl.UseShellExecute = $false
                $pinfoDl.CreateNoWindow = $true
                $pinfoDl.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                $procDl = [System.Diagnostics.Process]::Start($pinfoDl)
                Wait-ProcessWithUiPump -Proc $procDl -LogPrefix "[声紋モデル取得]"
                Protect-ModelFiles
            }
        }
    } elseif ($script:CurrentDeviceMode -eq "Npu" -and $script:HasNpu) {
        $devEnv = "npu"
        $deviceOptArg = "--device npu"

        # NPU モード時: Haas-Ja モデルの存在・リビジョン確認 & 自動取得/更新 (約640MB)。失敗時は ReazonSpeech で動作する
        Ensure-HaasJaModel -VenvPython $venvPython -Folder "haas-ja-onnx-npu" -MinDataBytes 500000000 -Flag "--haas-ja-npu" -SizeLabel "約640MB"
        Write-AppLog "推論デバイス: NPU 起動 (実験的) ($($script:NpuName) / Haas-Ja。準備が終わるまでは ReazonSpeech で動作します)" "INFO"
    } else {
        $devEnv = "cpu"
        $deviceOptArg = "--device cpu"
        Write-AppLog "推論デバイス: CPU 起動 (Haas-Ja / ゲーム・配信優先)" "INFO"

        # CPU モード時: Haas-Ja モデルの存在・リビジョン確認 & 自動取得/更新 (約860MB)。失敗時は ReazonSpeech で動作する
        Ensure-HaasJaModel -VenvPython $venvPython -Folder "haas-ja-onnx-int8dyn_mm" -MinDataBytes 800000000 -Flag "--haas-ja" -SizeLabel "約860MB"
    }

    $cmdArgs = "/d /s /c `"chcp 65001 >nul && `"$venvPython`" -B `"$transScript`" --input ws --serve 8833 --ws-host 0.0.0.0 --ws-port 8766 --punct-model 4class $engineArg $deviceOptArg >> `"$script:PythonLogFile`" 2>&1`""

    $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
    $pinfo.FileName = "cmd.exe"
    $pinfo.Arguments = $cmdArgs
    $pinfo.WorkingDirectory = $ProjectRoot
    $pinfo.UseShellExecute = $false
    $pinfo.CreateNoWindow = $true
    $pinfo.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
    $pinfo.Environment["PYTHONIOENCODING"] = "utf-8"
    $pinfo.Environment["PYTHONUTF8"] = "1"
    $pinfo.Environment["HAYAMIMI_DEVICE"] = $devEnv
    $curSysPath = [Environment]::GetEnvironmentVariable("PATH")
    $pinfo.Environment["PATH"] = "$venvScripts;$venvDir;$curSysPath"

    $script:ProcPython = [System.Diagnostics.Process]::Start($pinfo)
    $script:HealthCheckAttempts = 0
    $script:AsrWaitStartAttempt = 0
    $script:ReadyConsecutiveCount = 0
    $healthTimer.Start()
}

# Python venv アプリの停止処理
function Stop-PythonVenvApp {
    param([bool]$Silent = $false)
    if (-not $Silent) {
        Set-UIState "停止処理中..." $brushOrange $false $false
        Write-AppLog "Python プロセスを停止しています..." "INFO"
    }

    $killed = $false
    if ($script:ProcPython -and -not $script:ProcPython.HasExited) {
        try {
            Start-Process taskkill.exe -ArgumentList "/PID $($script:ProcPython.Id) /T /F" -Wait -NoNewWindow
            $killed = $true
        } catch {}
    }

    # 通常は taskkill で即座に終了。未登録やゾンビ残存時のみ WMI クエリで残骸プロセスをスキャン回収 (高速化)
    if (-not $killed -or (Test-AppRunning)) {
        try {
            Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*realtime_transcribe.py*" } | ForEach-Object {
                Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
            }
        } catch {}
    }

    $script:ProcPython = $null
    if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
    if (-not $Silent) {
        Write-AppLog "Python プロセスを停止しました。" "INFO"
        Set-UIState "停止中" $brushGray $true $false
    }
}

# hayamimi コンテナ停止処理
function Stop-HayamimiContainer {
    param([bool]$Silent = $false)
    if (-not $Silent) {
        Write-AppLog "hayamimi コンテナを停止しています..." "INFO"
    }
    Update-ContainerLogFile
    if ($script:WslcCmd) {
        try {
            $pinfoStop = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoStop.FileName = $script:WslcCmd
            $pinfoStop.Arguments = "stop $ContainerName"
            $pinfoStop.UseShellExecute = $false
            $pinfoStop.CreateNoWindow = $true
            $procStop = [System.Diagnostics.Process]::Start($pinfoStop)
            $procStop.WaitForExit()
        } catch {}

        try {
            $pinfoRm = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoRm.FileName = $script:WslcCmd
            $pinfoRm.Arguments = "remove $ContainerName"
            $pinfoRm.UseShellExecute = $false
            $pinfoRm.CreateNoWindow = $true
            $procRm = [System.Diagnostics.Process]::Start($pinfoRm)
            $procRm.WaitForExit()
        } catch {}
    }
    if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
    if (-not $Silent) {
        Write-AppLog "コンテナを正常に終了・クリーンアップしました。" "INFO"
        Set-UIState "停止中" $brushGray $true $false
    }
}

# 残留プロセスおよび占有ポート (8833, 8766) の徹底クリーンアップ関数
function Cleanup-ResidualProcesses {
    param([bool]$LogOutput = $true)
    if ($LogOutput) {
        Write-AppLog "残留プロセスおよび待機ポート (8833, 8766) のクリーンアップを実行しています..." "INFO"
    }

    # 1. realtime_transcribe / subtitle_server を含むプロセスの強制終了
    try {
        Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
            $_.CommandLine -match "realtime_transcribe\.py|subtitle_server\.py"
        } | ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        }
    } catch {}

    # 2. ポート 8833 (HTTP) および 8766 (WebSocket) を占有しているプロセスの特定と安全な解放 (M-11)
    try {
        $ports = @(8833, 8766)
        if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
            foreach ($p in $ports) {
                $conns = Get-NetTCPConnection -LocalPort $p -ErrorAction SilentlyContinue
                if ($conns) {
                    $pids = $conns | Select-Object -ExpandProperty OwningProcess -Unique
                    foreach ($procId in $pids) {
                        if ($procId -gt 4 -and $procId -ne $PID) {
                            $targetProc = Get-Process -Id $procId -ErrorAction SilentlyContinue
                            if ($targetProc) {
                                $procName = $targetProc.ProcessName.ToLower()
                                $isHayamimiProcess = $false
                                if ($procName -match 'python|cmd') {
                                    $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $procId" -ErrorAction SilentlyContinue
                                    if ($cim -and ($cim.CommandLine -match 'hayamimi|realtime_transcribe|subtitle_server')) {
                                        $isHayamimiProcess = $true
                                    } elseif ($procName -match 'python' -and $targetProc.Path -like '*hayamimi*') {
                                        $isHayamimiProcess = $true
                                    }
                                }
                                if ($isHayamimiProcess) {
                                    if ($LogOutput) {
                                        Write-AppLog "hayamimi の残留プロセス ($($targetProc.ProcessName), PID: $procId) を解放します..." "INFO"
                                    }
                                    Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
                                } else {
                                    if ($LogOutput) {
                                        Write-AppLog "警告: ポート $p は別プロセス ($($targetProc.ProcessName), PID: $procId) に使用されています（安全のため自動終了は行いません）。" "WARN"
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    } catch {}

    # 3. WSL Containers のコンテナ強制クリーンアップ
    if ($script:WslcCmd) {
        try {
            $pinfoRm = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoRm.FileName = $script:WslcCmd
            $pinfoRm.Arguments = "stop $ContainerName"
            $pinfoRm.UseShellExecute = $false
            $pinfoRm.CreateNoWindow = $true
            $p = [System.Diagnostics.Process]::Start($pinfoRm)
            $p.WaitForExit()
        } catch {}
        try {
            $pinfoRm2 = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoRm2.FileName = $script:WslcCmd
            $pinfoRm2.Arguments = "remove $ContainerName"
            $pinfoRm2.UseShellExecute = $false
            $pinfoRm2.CreateNoWindow = $true
            $p2 = [System.Diagnostics.Process]::Start($pinfoRm2)
            $p2.WaitForExit()
        } catch {}
    }
}

# アプリ再起動メイン関数
function Invoke-RestartApp {
    try {
        Write-AppLog "【再起動】アプリの再起動処理を開始します..." "INFO"
        Set-UIState "再起動中..." $brushOrange $false $false $false

        if ($healthTimer) { $healthTimer.Stop() }

        # 1. 稼働中アプリの停止
        if ($script:CurrentEngineMode -eq "Venv") {
            Stop-PythonVenvApp -Silent $true
        } else {
            Stop-HayamimiContainer -Silent $true
        }

        # 2. 残留プロセス・ポートの徹底クリーンアップ
        Cleanup-ResidualProcesses -LogOutput $true

        # 3. OSソケット解放待機 (TIME_WAIT対策)
        Start-Sleep -Milliseconds 800

        # 4. アプリ再起動の実行
        Write-AppLog "【再起動】プロセスクリーンアップ完了。起動処理を開始します..." "INFO"
        if ($script:CurrentEngineMode -eq "Venv") {
            Start-PythonVenvApp
        } else {
            $imgState = Test-ContainerImageUpToDate
            if (-not $imgState.upToDate) {
                $isRebuild = ($imgState.reason -ne "no_image")
                $preferPull = ($imgState.reason -ne "source_changed")
                if ($isRebuild) {
                    Write-AppLog "【自動更新】コンテナイメージが旧バージョン (理由: $($imgState.reason) / 現: v$($imgState.currentVer)) のため、最新イメージを取得・更新してから再起動します..." "INFO"
                } else {
                    Write-AppLog "【初回検知】hayamimi コンテナイメージが未取得です。Docker Hub から取得（または自動ビルド）後に起動します..." "INFO"
                }
                Invoke-BuildContainerImage -Force $isRebuild -AutoStart $true -PreferPull $preferPull | Out-Null
                return
            }
            Start-HayamimiContainer
        }
    } catch {
        Write-AppLog "再起動処理中にエラーが発生しました: $_" "ERROR"
        Set-UIState "エラー" $brushRed $true $false $true
    }
}

# WSL 3.0 (WSL Containers) 自動インストール関数
function Invoke-InstallWslContainers {
    try {
        Write-AppLog "WSL 3.0 / WSL Containers の自動セットアップを開始します..."
        $installScript = @'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "===================================================" -ForegroundColor Cyan
Write-Host "  hayamimi - WSL 3.0 / WSL Containers 自動セットアップ" -ForegroundColor Cyan
Write-Host "===================================================" -ForegroundColor Cyan
Write-Host ""

# 0. Windows 仮想化基盤 (VirtualMachinePlatform) & Hypervisor の有効化
$script:RebootNeeded = $false
Write-Host "[ステップ 1/5] Windows 仮想化機能 (VirtualMachinePlatform) を有効化しています..." -ForegroundColor Yellow
try {
    Write-Host "実行中: DISM (VirtualMachinePlatform & Subsystem-Linux)..."
    $pDism1 = Start-Process dism.exe -ArgumentList "/online /enable-feature /featurename:VirtualMachinePlatform /all /norestart" -Wait -PassThru -NoNewWindow
    $pDism2 = Start-Process dism.exe -ArgumentList "/online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart" -Wait -PassThru -NoNewWindow
    Start-Process bcdedit.exe -ArgumentList "/set hypervisorlaunchtype auto" -Wait -NoNewWindow

    if ($pDism1.ExitCode -eq 3010 -or $pDism2.ExitCode -eq 3010) {
        $script:RebootNeeded = $true
    }
} catch {
    Write-Host "DISM 機能有効化スキップ: $_" -ForegroundColor DarkGray
}

# 1. WSL 自体の存在確認
$hasWsl = (where.exe wsl 2>$null)
if (-not $hasWsl) {
    Write-Host ""
    Write-Host "[ステップ 2/5] Windows Subsystem for Linux (WSL) 基盤を新規インストールしています..." -ForegroundColor Yellow
    Write-Host "実行中: wsl.exe --install --no-distribution"
    wsl.exe --install --no-distribution
} else {
    Write-Host ""
    Write-Host "[ステップ 2/5] WSL 基盤は検出されました。" -ForegroundColor Green
}

# 2. WSL を最新版に更新
Write-Host ""
Write-Host "[ステップ 3/5] WSL パッケージを最新版に更新しています..." -ForegroundColor Yellow
Write-Host "実行中: wsl.exe --update"
wsl.exe --update

# 3. プレリリース (WSL 3.0 / wslc) パッケージの適用チェック
$hasWslc = (where.exe wslc 2>$null)
if (-not $hasWslc -and -not (Test-Path "C:\Program Files\WSL\wslc.exe")) {
    Write-Host ""
    Write-Host "[ステップ 4/5] WSL 3.0 (wslc) プレリリース版パッケージを取得しています..." -ForegroundColor Yellow
    Write-Host "実行中: wsl.exe --update --pre-release"
    wsl.exe --update --pre-release
}

# 4. フォールバック: GitHub 公式リリースからの直接インストール (Store 制限等の環境向け)
$hasWslc = (where.exe wslc 2>$null)
if (-not $hasWslc -and -not (Test-Path "C:\Program Files\WSL\wslc.exe")) {
    Write-Host ""
    Write-Host "[ステップ 5/5] GitHub から最新の WSL x64 インストーラーを直接取得しています..." -ForegroundColor Yellow
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
        $apiUrl = "https://api.github.com/repos/microsoft/WSL/releases"
        $headers = @{ "User-Agent" = "hayamimi-installer" }
        $releases = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 15
        
        $targetAsset = $null
        foreach ($rel in $releases) {
            $msiAsset = $rel.assets | Where-Object { $_.name -match "wsl.*x64.*\.msi" } | Select-Object -First 1
            if ($msiAsset) {
                $targetAsset = $msiAsset
                break
            }
        }

        if ($targetAsset) {
            $tempMsi = [System.IO.Path]::Combine($env:TEMP, $targetAsset.name)
            Write-Host "ダウンロード中: $($targetAsset.browser_download_url)"
            Invoke-WebRequest -Uri $targetAsset.browser_download_url -OutFile $tempMsi
            Write-Host "MSI パッケージをインストール中..."
            Start-Process msiexec.exe -ArgumentList "/i `"$tempMsi`" /quiet /norestart" -Wait
        }
    } catch {
        Write-Host "GitHub からの直接取得エラー: $_" -ForegroundColor Red
    }
}

# 5. PATH 環境変数の確認と登録
$wslDir = "C:\Program Files\WSL"
if (Test-Path (Join-Path $wslDir "wslc.exe")) {
    try {
        $curSysPath = [Environment]::GetEnvironmentVariable("Path", "Machine")
        if ($curSysPath -notlike "*$wslDir*") {
            [Environment]::SetEnvironmentVariable("Path", "$curSysPath;$wslDir", "Machine")
            Write-Host "環境変数 PATH に '$wslDir' を追加しました。" -ForegroundColor Green
        }
    } catch {}
}

Write-Host ""
Write-Host "===================================================" -ForegroundColor Green
Write-Host "  WSL 3.0 & 仮想化基盤のセットアップが完了しました！" -ForegroundColor Green
Write-Host "===================================================" -ForegroundColor Green
if ($script:RebootNeeded) {
    Write-Host "【重要】仮想マシンプラットフォームを新規に有効化したため、" -ForegroundColor Yellow
    Write-Host "        仮想化機能の完全適用には PC の再起動が必要です。" -ForegroundColor Yellow
} else {
    Write-Host "※ 新規に WSL を有効化した場合は、PC の再起動が必要になる場合があります。" -ForegroundColor Cyan
}
Write-Host "このウィンドウを閉じると、ランチャーで自動認識されます。"
Write-Host ""
Read-Host "Enterキーを押して終了してください..."
'@

        $uniqueId = [System.Guid]::NewGuid().ToString("N")
        $scriptBlockFile = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "install_wsl3_$uniqueId.ps1")
        [System.IO.File]::WriteAllText($scriptBlockFile, $installScript, [System.Text.Encoding]::UTF8)

        $proc = Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$scriptBlockFile`"" -PassThru
        $proc.WaitForExit()
        Remove-Item -Path $scriptBlockFile -Force -ErrorAction SilentlyContinue

        # システム環境変数 PATH のリロード (現在のプロセス)
        try {
            $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
            $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
            $env:Path = "$machinePath;$userPath;C:\Program Files\WSL"
        } catch {}

        # 再検出
        $script:WslcCmd = Get-WslcCommand
        if ($script:WslcCmd) {
            Write-AppLog "✔ WSL 3.0 (WSL Containers) が正常にインストール・検出されました: $script:WslcCmd"
            if ($wslcAlertBanner) { $wslcAlertBanner.Visibility = "Collapsed" }
            $runtimeBadge.Text = "WSL3 Native"
            $runtimeBadge.Foreground = $brushGreen
            Set-UIState "停止中" $brushGray $true $false
            return $true
        } else {
            Write-AppLog "WSL更新後も wslc.exe が見つかりませんでした。PC再起動後に再度お試しください。" "WARN"
            return $false
        }
    } catch {
        Write-AppLog "管理者権限プロンプトの起動がキャンセルされたか失敗しました: $_" "WARN"
        return $false
    }
}

# コンテナ起動処理本体
function Start-HayamimiContainer {
    try {
        Set-UIState "起動中..." $brushOrange $false $false
        Write-AppLog "hayamimi コンテナの起動処理を開始します..."

        # container.log の初期化
        $script:LastContainerLogLineCount = 0
        $initHeader = "# === hayamimi コンテナ起動: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===`r`n"
        try {
            [System.IO.File]::WriteAllText($ContainerLogFile, $initHeader, [System.Text.Encoding]::UTF8)
        } catch {}

        # 既存コンテナの安全な停止・削除
        try {
            $pinfoStop = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoStop.FileName = $script:WslcCmd
            $pinfoStop.Arguments = "stop $ContainerName"
            $pinfoStop.UseShellExecute = $false
            $pinfoStop.CreateNoWindow = $true
            $procStop = [System.Diagnostics.Process]::Start($pinfoStop)
            $procStop.WaitForExit()

            $pinfoRm = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoRm.FileName = $script:WslcCmd
            $pinfoRm.Arguments = "remove $ContainerName"
            $pinfoRm.UseShellExecute = $false
            $pinfoRm.CreateNoWindow = $true
            $procRm = [System.Diagnostics.Process]::Start($pinfoRm)
            $procRm.WaitForExit()
        } catch {}

        # models および config ディレクトリ作成 (モデルと設定の永続化)
        $modelsDir = Join-Path $ProjectRoot "models"
        if (-not (Test-Path $modelsDir)) {
            New-Item -ItemType Directory -Path $modelsDir -Force | Out-Null
            Write-AppLog "models ディレクトリを作成しました: $modelsDir"
        }
        $configDir = Join-Path $ProjectRoot "config"
        if (-not (Test-Path $configDir)) {
            New-Item -ItemType Directory -Path $configDir -Force | Out-Null
            Write-AppLog "config ディレクトリを作成しました: $configDir"
        }

        # 推論デバイス オプション (NVIDIA GPU パススルー & HAYAMIMI_DEVICE)
        $useGpu = ($script:CurrentDeviceMode -eq "Gpu" -and $script:HasNvidiaGpu)
        $gpuArg = ""
        $devEnvArg = "-e HAYAMIMI_DEVICE=cpu "
        if ($useGpu) {
            $gpuArg = "--gpus all "
            $devEnvArg = "-e HAYAMIMI_DEVICE=cuda "
            Write-AppLog "GPU 加速モードで起動します: NVIDIA GPU パススルー (--gpus all) を有効化" "INFO"
        } else {
            Write-AppLog "CPU 起動モードで起動します: GPU/VRAM負荷ゼロ (ゲーム・配信優先)" "INFO"
        }

        # コンテナ起動 (wslc run -d)
        Write-AppLog "wslc run を実行中 (ポート 8833, 8766)..."
        $volumeModels = "${modelsDir}:/app/models"
        $volumeConfig = "${configDir}:/app/config"

        $pinfo = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfo.FileName = $script:WslcCmd
        $pinfo.Arguments = "run -d --name $ContainerName $gpuArg$devEnvArg-p 8833:8833 -p 8766:8766 -v `"$volumeModels`" -v `"$volumeConfig`" $ImageName --translate en"
        $pinfo.RedirectStandardOutput = $true
        $pinfo.RedirectStandardError = $true
        $pinfo.UseShellExecute = $false
        $pinfo.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($pinfo)
        $stdout = $proc.StandardOutput.ReadToEnd()
        $stderr = $proc.StandardError.ReadToEnd()
        $proc.WaitForExit()

        # 万一 --gpus all による起動が失敗した場合、GPUなしでフォールバック再試行
        if ($proc.ExitCode -ne 0 -and $gpuArg -ne "") {
            Write-AppLog "GPU パススルー起動で問題が発生したため、CPU モードで再試行します..." "WARN"
            $pinfo.Arguments = "run -d --name $ContainerName -e HAYAMIMI_DEVICE=cpu -p 8833:8833 -p 8766:8766 -v `"$volumeModels`" -v `"$volumeConfig`" $ImageName --translate en"
            $proc = [System.Diagnostics.Process]::Start($pinfo)
            $stdout = $proc.StandardOutput.ReadToEnd()
            $stderr = $proc.StandardError.ReadToEnd()
            $proc.WaitForExit()
        }

        if ($proc.ExitCode -ne 0) {
            Write-AppLog "エラー: コンテナの起動に失敗しました (ExitCode: $($proc.ExitCode))" "ERROR"
            if ($stdout) { Write-AppLog "標準出力: $stdout" "ERROR" }
            if ($stderr) { Write-AppLog "標準エラー: $stderr" "ERROR" }
            Update-ContainerLogFile -EchoToGui $true
            Set-UIState "起動失敗" $brushRed $true $false

            # イメージ未検出エラーなら自動ビルドを促す
            if ($stderr -match "IMAGE_NOT_FOUND|pull access denied") {
                $askBuild = Show-AppConfirm -Message "コンテナイメージ ($ImageName) が見つかりませんでした。`r`n`r`n今すぐローカルでイメージをビルドしますか？" -Title "コンテナイメージの構築 - hayamimi"
                if ($askBuild -eq [System.Windows.MessageBoxResult]::Yes) {
                    Invoke-BuildContainerImage -Force $false -AutoStart $true | Out-Null
                }
            }
            return
        }

        $containerId = $stdout.Trim()
        Write-AppLog "コンテナプロセスが開始されました (ID: $containerId)"
        Write-AppLog "※ 初回起動時はモデルのダウンロード (約1.7GB) のため、起動完了まで数分かかります。" "INFO"
        Write-AppLog "※ 進行状況は下のログおよび logs/container.log に随時表示されます。" "INFO"
        Write-AppLog "サーバー初期化とポート8833の待機を確認しています..." "INFO"

        # 起動直後のコンテナ状態を診断ログ出力
        try {
            $pinfoDiag = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoDiag.FileName = $script:WslcCmd
            $pinfoDiag.Arguments = "inspect $ContainerName"
            $pinfoDiag.RedirectStandardOutput = $true
            $pinfoDiag.UseShellExecute = $false
            $pinfoDiag.CreateNoWindow = $true
            $procDiag = [System.Diagnostics.Process]::Start($pinfoDiag)
            $diagRaw = $procDiag.StandardOutput.ReadToEnd()
            $procDiag.WaitForExit(1000) | Out-Null
            if ($diagRaw -match '"Status"\s*:\s*"([^"]+)"') {
                Write-AppLog "コンテナ初期ステータス: $($Matches[1])" "INFO"
            }
        } catch {}

        Update-ContainerLogFile -EchoToGui $true
        $script:HealthCheckAttempts = 0
        $script:AsrWaitStartAttempt = 0
        $script:ContainerDeadCount = 0
        $script:ReadyConsecutiveCount = 0
        $healthTimer.Start()

    } catch {
        Write-AppLog "起動処理中に例外が発生しました: $($_.Exception.ToString())" "ERROR"
        Set-UIState "エラー" $brushRed $true $false
    }
}

# ビルド状態変数
$script:BuildLogFile = Join-Path $LogsDir "build.log"
$script:LastBuildLogLineCount = 0
$script:ProcBuild = $null
$script:BuildAutoStart = $false

# コンテナイメージの取得 / ビルド / リビルド関数 (Docker Hub 優先 + ローカルビルドフォールバック)
function Invoke-BuildContainerImage {
    param(
        [bool]$Force = $false,
        [bool]$AutoStart = $false,
        [bool]$PreferPull = $true
    )

    if (-not $script:WslcCmd) {
        Write-AppLog "WSL Containers (wslc.exe) が利用できません。先に WSL 3.0 をセットアップしてください。" "ERROR"
        return $false
    }

    if (Test-ContainerRunning) {
        Write-AppLog "ビルドのため、稼働中のコンテナを停止・削除します..."
        try {
            $pinfoStop = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoStop.FileName = $script:WslcCmd
            $pinfoStop.Arguments = "stop $ContainerName"
            $pinfoStop.UseShellExecute = $false
            $pinfoStop.CreateNoWindow = $true
            $procStop = [System.Diagnostics.Process]::Start($pinfoStop)
            $procStop.WaitForExit()

            $pinfoRm = [System.Diagnostics.ProcessStartInfo]::new()
            $pinfoRm.FileName = $script:WslcCmd
            $pinfoRm.Arguments = "remove $ContainerName"
            $pinfoRm.UseShellExecute = $false
            $pinfoRm.CreateNoWindow = $true
            $procRm = [System.Diagnostics.Process]::Start($pinfoRm)
            $procRm.WaitForExit()
        } catch {}
    }

    Set-UIState "イメージ構築中..." $brushOrange $false $false
    if ($btnRebuild) { $btnRebuild.IsEnabled = $false }
    if ($btnUpdateWsl) { $btnUpdateWsl.IsEnabled = $false }

    $script:PendingBuildFingerprint = Get-ContainerSourceFingerprint
    $actionName = if ($Force) { "更新 (リビルド)" } else { "初回取得 / ビルド" }
    Write-AppLog "=========================================="
    Write-AppLog "コンテナイメージの $actionName を開始します..." "INFO"
    Write-AppLog "ビルドディレクトリ: $ProjectRoot" "INFO"
    if ($PreferPull) {
        Write-AppLog "Docker Hub から事前ビルドイメージ ($ImageName) を取得します (失敗時はローカルビルドへ自動切替)" "INFO"
    } else {
        Write-AppLog "実行: wslc build -t $ImageName ." "INFO"
    }
    Write-AppLog "※ 環境により数分かかります。完了までそのままお待ちください..." "INFO"

    $script:BuildAutoStart = $AutoStart
    $script:LastBuildLogLineCount = 0

    try {
        if (Test-Path $script:BuildLogFile) {
            Remove-Item -Path $script:BuildLogFile -Force -ErrorAction SilentlyContinue
        }
        [System.IO.File]::WriteAllText($script:BuildLogFile, "# hayamimi build log`r`n", [System.Text.Encoding]::UTF8)

        $cmdInner = if ($PreferPull) {
            "(`"$script:WslcCmd`" pull $ImageName || `"$script:WslcCmd`" build -t $ImageName .) > `"$script:BuildLogFile`" 2>&1"
        } else {
            "`"$script:WslcCmd`" build -t $ImageName . > `"$script:BuildLogFile`" 2>&1"
        }
        $pinfoBuild = [System.Diagnostics.ProcessStartInfo]::new()
        $pinfoBuild.FileName = "cmd.exe"
        $pinfoBuild.Arguments = "/d /s /c `"$cmdInner`""
        $pinfoBuild.WorkingDirectory = $ProjectRoot
        $pinfoBuild.UseShellExecute = $false
        $pinfoBuild.CreateNoWindow = $true

        $script:ProcBuild = [System.Diagnostics.Process]::Start($pinfoBuild)
        $buildTimer.Start()
        return $true
    } catch {
        $script:PendingBuildFingerprint = $null
        if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
        if ($btnUpdateWsl) { $btnUpdateWsl.IsEnabled = $true }
        Write-AppLog "ビルドプロセスの起動に失敗しました: $_" "ERROR"
        Set-UIState "エラー" $brushRed $true $false
        return $false
    }
}

# バージョン文字列を [version] オブジェクトに変換するヘルパー
function Get-ParsedVersion {
    param([string]$verText)
    if (-not $verText) { return $null }
    if ($verText -match '(\d+\.\d+\.\d+(\.\d+)?)') {
        try {
            return [version]$matches[1]
        } catch {
            return $null
        }
    }
    return $null
}

# GitHub の最新バージョン確認関数
# GitHub の最新バージョン確認関数 (承認済み動詞 Test- を適用)
function Test-AppUpdate {
    param(
        [switch]$PromptUser,
        [switch]$SilentOnLatest,
        [switch]$AutoCheck
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12

        $url = $script:VersionCheckUrl
        # キャッシュ回避用クエリパラメータ (Unixタイムスタンプ秒)
        $randSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $reqUrl = "${url}?_t=${randSec}"

        Write-AppLog "GitHub (version.txt) から最新バージョンを確認中..." "INFO"

        $req = [System.Net.HttpWebRequest]::Create($reqUrl)
        $req.Timeout = 4000
        $req.ReadWriteTimeout = 4000
        $req.UserAgent = "hayamimi-launcher/$script:AppVersion"
        $req.Headers.Add("Cache-Control", "no-cache")

        $resp = $req.GetResponse()
        Write-AppLog "[更新確認] HTTP $([int]$resp.StatusCode) / 取得 $($sw.ElapsedMilliseconds)ms / URL=$url" "INFO"
        $stream = $resp.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $remoteVerRaw = $reader.ReadToEnd().Trim()
        $reader.Close()
        $stream.Close()
        $resp.Close()

        $remoteVer = Get-ParsedVersion $remoteVerRaw
        # 起動時に読んだ版ではなく、ディスク上の version.txt を優先する (更新後の再確認で古い値を使わないため)
        $diskVerRaw = Get-LocalVersionFromDisk
        $localVer = Get-ParsedVersion $(if ($diskVerRaw) { $diskVerRaw } else { $script:AppVersion })
        $script:LastRemoteVer = $remoteVer
        Write-AppLog "[更新確認] remote='$remoteVerRaw' (解析: $remoteVer) / local(disk)='$diskVerRaw' / local(起動時)='$script:AppVersion' (解析: $localVer)" "INFO"

        if ($remoteVer -and $localVer) {
            if ($remoteVer -gt $localVer) {
                Write-AppLog "📢 新しいバージョン (v$remoteVer) が公開されています！（現在のバージョン: v$localVer）" "WARN"

                # UI の更新ボタンを強調表示
                if ($btnUpdateApp) {
                    $btnUpdateApp.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#064E3B")
                    $btnUpdateApp.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#10B981")
                    $btnUpdateApp.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#34D399")
                    $btnUpdateApp.ToolTip = "新しいバージョン (v$remoteVer) にアップデートできます"
                }
                if ($btnUpdateAppIcon) {
                    $btnUpdateAppIcon.Text = "🔔"
                }
                if ($btnUpdateAppText) {
                    $btnUpdateAppText.Text = "最新版 (v$remoteVer) に更新"
                }
                if ($updateDescText) {
                    $updateDescText.Text = "📢 新しいバージョン (v$remoteVer) が利用可能です！"
                    $updateDescText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#34D399")
                }

                $failedVer = Get-UpdateFailedVersion
                if ($AutoCheck -and $failedVer -and ($failedVer -eq "$remoteVer")) {
                    Write-AppLog "[更新確認] v$remoteVer への更新は前回失敗しているため、起動時の自動ダイアログを省略します。更新ボタンから再試行できます。(原因は上の [更新] ログを参照)" "WARN"
                    return $true
                }

                if ($PromptUser) {
                    $ask = Show-AppConfirm -Message "新しいバージョン (v$remoteVer) が公開されています。`r`n`r`n現在のバージョン: v$localVer`r`n最新のバージョン: v$remoteVer`r`n`r`n今すぐ最新版にアップデートしますか？`r`n（アップデート後、ランチャーは自動で再起動します）" -Title "アップデートの確認 - hayamimi"
                    if ($ask -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-UpdateAppCode -AutoConfirm
                    }
                }
                return $true
            } else {
                if (Get-UpdateFailedVersion) { Set-UpdateFailedVersion $null }
                if (-not $SilentOnLatest) {
                    Write-AppLog "✔ hayamimi は最新バージョン (v$localVer) です。" "INFO"
                }
                return $false
            }
        } else {
            Write-AppLog "バージョン情報の解析に失敗しました: '$remoteVerRaw'" "WARN"
            return $false
        }
    } catch {
        Write-AppLog "バージョン確認をスキップしました (オフラインまたは接続タイムアウト): $($_.Exception.GetType().Name): $($_.Exception.Message) / 経過 $($sw.ElapsedMilliseconds)ms / URL=$($script:VersionCheckUrl)" "WARN"
        return $false
    }
}

# 本体の最新コード取得（アップデート）関数
function Invoke-UpdateAppCode {
    param([switch]$AutoConfirm)

    try {
        if (-not $AutoConfirm) {
            $confirm = Show-AppConfirm -Message "GitHub (Maximilian2022/hayamimi) から最新のソースコードを取得（アップデート）しますか？`r`n`r`n※ 取得完了後、ランチャーが自動再起動され最新機能が反映されます。" -Title "本体のアップデート - hayamimi"
            if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
        }

        Write-AppLog "=========================================="
        Write-AppLog "本体の最新コード取得（アップデート）を開始します..." "INFO"
        Set-UIState "更新取得中..." $brushOrange $false $false
        if ($btnUpdateApp) { $btnUpdateApp.IsEnabled = $false }
        if ($btnRebuild) { $btnRebuild.IsEnabled = $false }

        $updateSuccess = $false
        # アップデート前の自動設定バックアップ (万が一の障害防止)
        try {
            $cfgSrc = Join-Path $ProjectRoot "config"
            if (Test-Path $cfgSrc) {
                $backupDir = Join-Path $ProjectRoot ("config_backups\backup_" + (Get-Date -Format "yyyyMMdd_HHmmss"))
                New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
                Copy-Item -Path (Join-Path $cfgSrc "*") -Destination $backupDir -Recurse -Force -ErrorAction SilentlyContinue
                Write-AppLog "アップデート前の設定バックアップを作成しました: $backupDir" "INFO"
            }
        } catch {
            Write-AppLog "設定バックアップ作成中に警告: $_" "WARN"
        }
        $hasGit = $false
        $updateSw = [System.Diagnostics.Stopwatch]::StartNew()
        $verBefore = Get-LocalVersionFromDisk
        $expectedVer = $script:LastRemoteVer
        Write-AppLog "[更新] 開始: ProjectRoot=$ProjectRoot / 更新前 version.txt='$verBefore' / 目標 v$expectedVer" "INFO"

        # 更新が実際に反映されたか (ディスク上の version.txt が目標版以上か) を確認する
        $verifyApplied = {
            $diskRaw = Get-LocalVersionFromDisk
            $diskVer = Get-ParsedVersion $diskRaw
            if (-not $expectedVer) { return $true }   # 目標が不明なら検証できない
            $ok = ($diskVer -and ($diskVer -ge $expectedVer))
            $lvl = if ($ok) { "INFO" } else { "WARN" }
            $st = if ($ok) { "反映済み" } else { "未反映" }
            Write-AppLog "[更新] 反映確認: version.txt(ディスク)='$diskRaw' / 目標 v$expectedVer → $st" $lvl
            return $ok
        }

        # 1. git の存在確認
        try {
            $gitCmd = where.exe git 2>$null
            $hasDotGit = Test-Path (Join-Path $ProjectRoot ".git")
            Write-AppLog "[更新] where.exe git = '$gitCmd' / .git 有無 = $hasDotGit" "INFO"
            if ($gitCmd -and $hasDotGit) {
                $hasGit = $true
            }
        } catch {
            Write-AppLog "[更新] git の存在確認で例外: $($_.Exception.Message)" "WARN"
        }

        if ($hasGit) {
            try {
                $gitOrigin = Invoke-GitCapture @("remote", "get-url", "origin")
                $headBefore = Invoke-GitCapture @("rev-parse", "--short", "HEAD")
                $dirty = Invoke-GitCapture @("status", "--porcelain")
                $dirtyLines = if ($dirty.Out) { @($dirty.Out -split "`r?`n") } else { @() }
                Write-AppLog "[更新] git origin=$($gitOrigin.Out) / HEAD(更新前)=$($headBefore.Out) / 未コミット変更=$($dirtyLines.Count)件" "INFO"
                if ($dirtyLines.Count -gt 0) {
                    Write-AppLogBatch -Messages ($dirtyLines | Select-Object -First 10 | ForEach-Object { "[更新] 変更あり: $_" }) -Level "WARN"
                }
                if ($gitOrigin.Out -and $gitOrigin.Out -notmatch "hayamimi-live") {
                    Write-AppLog "[更新] origin が hayamimi-live ではありません。版確認先と取得先が食い違っている可能性があります。" "WARN"
                }
            } catch {
                Write-AppLog "[更新] git 事前情報の取得に失敗: $($_.Exception.Message)" "WARN"
            }

            Write-AppLog "Git リポジトリを検出しました。git pull を実行中..." "INFO"
            $pull = Invoke-GitCapture @("pull", "origin", "main")
            if ($pull.Error) {
                Write-AppLog "[更新] git の起動自体に失敗 (SAC/セキュリティ製品によるブロックの可能性): $($pull.Error)" "ERROR"
            }
            if ($pull.Out) {
                Write-AppLogBatch -Messages (($pull.Out -split "`r?`n") | Where-Object { $_.Trim() } | ForEach-Object { "[Git] $_" }) -Level "INFO"
            }
            if ($pull.Err) {
                $errLevel = if ($pull.Code -eq 0) { "INFO" } else { "WARN" }
                Write-AppLogBatch -Messages (($pull.Err -split "`r?`n") | Where-Object { $_.Trim() } | ForEach-Object { "[Git stderr] $_" }) -Level $errLevel
            }
            Write-AppLog "[更新] git pull 終了コード=$($pull.Code) / 経過 $($updateSw.ElapsedMilliseconds)ms" "INFO"
            $headAfter = Invoke-GitCapture @("rev-parse", "--short", "HEAD")
            Write-AppLog "[更新] HEAD(更新後)=$($headAfter.Out)" "INFO"

            if ($pull.Code -eq 0) {
                if (& $verifyApplied) {
                    Write-AppLog "✔ Git による最新コードの取得が正常に完了しました！" "INFO"
                    $updateSuccess = $true
                } else {
                    Write-AppLog "[更新] git pull は成功しましたが version.txt が上がっていません (origin が古いリポジトリ等)。ZIP 取得に切り替えます..." "WARN"
                }
            } else {
                Write-AppLog "Git pull に失敗したため、GitHub からの直接ダウンロードに切り替えます..." "WARN"
            }
        }

        # 2. Git がない、git pull 失敗、または pull しても版が上がらない場合は GitHub ZIP 直接取得
        if (-not $updateSuccess) {
            $tempZip = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "hayamimi-latest.zip")
            $tempExtract = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "hayamimi-extract-" + [System.Guid]::NewGuid().ToString("N"))
            $copyErrors = [System.Collections.Generic.List[string]]::new()
            try {
                Write-AppLog "GitHub から最新ソースコードアーカイブを取得中..." "INFO"
                $zipUrl = "https://github.com/Maximilian2022/hayamimi-live/archive/refs/heads/main.zip"

                try {
                    Invoke-WebRequest -Uri $zipUrl -OutFile $tempZip -TimeoutSec 30
                } catch {
                    Write-AppLog "[更新] ZIP 取得失敗 ($zipUrl): $($_.Exception.Message) → 旧 URL を試します" "WARN"
                    $fallbackZipUrl = "https://github.com/Maximilian2022/hayamimi/archive/refs/heads/main.zip"
                    Invoke-WebRequest -Uri $fallbackZipUrl -OutFile $tempZip -TimeoutSec 30
                }
                Write-AppLog "[更新] ZIP 取得完了: $((Get-Item $tempZip).Length) bytes" "INFO"
                # 展開前に ZIP ファイル自体の Mark of the Web (Zone.Identifier) を除去し、スマートアプリコントロールの誤検知を防止
                try { Unblock-File -LiteralPath $tempZip -ErrorAction Stop } catch { Write-AppLog "[更新] ZIP の Unblock に失敗: $($_.Exception.Message)" "WARN" }
                Expand-Archive -Path $tempZip -DestinationPath $tempExtract -Force
                Write-AppLog "[更新] ZIP 展開完了: $tempExtract" "INFO"

                # 展開フォルダ内のファイルをプロジェクトルートに安全上書き (.venv / .venv_gpu / models / logs / config / scratch / .git は保持)
                $innerDir = Get-ChildItem -Path $tempExtract -Directory | Select-Object -First 1
                if (-not $innerDir) {
                    Write-AppLog "[更新] ZIP の中身が空です" "ERROR"
                } else {
                    $copied = 0
                    $srcFiles = Get-ChildItem -Path $innerDir.FullName -Recurse -File
                    $skipTop = @(".git", ".venv", ".venv_gpu", "models", "logs", "config", "profiles", "scratch", "config_backups")
                    foreach ($f in $srcFiles) {
                        $rel = $f.FullName.Substring($innerDir.FullName.Length).TrimStart('\', '/')
                        $top = ($rel -split '[\\/]')[0]
                        if ($top -in $skipTop) { continue }
                        $dest = Join-Path $ProjectRoot $rel
                        try {
                            $destDir = Split-Path -Parent $dest
                            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
                            $copied++
                        } catch {
                            $copyErrors.Add("$rel : $($_.Exception.Message)")
                        }
                    }
                    $copyLevel = if ($copyErrors.Count -eq 0) { "INFO" } else { "WARN" }
                    Write-AppLog "[更新] ファイル反映: 成功 ${copied} 件 / 失敗 $($copyErrors.Count) 件" $copyLevel
                    if ($copyErrors.Count -gt 0) {
                        Write-AppLogBatch -Messages ($copyErrors | Select-Object -First 20 | ForEach-Object { "[更新] コピー失敗: $_" }) -Level "WARN"
                    }

                    # 過去の二重ネストフォルダの自己修復
                    $cleanCandidateDirs = @("scripts", "docs", "tests", "demo", "mobile", "nginx", ".github")
                    foreach ($cand in $cleanCandidateDirs) {
                        $pDir = Join-Path $ProjectRoot $cand
                        $nDir = Join-Path $pDir $cand
                        if ((Test-Path $pDir) -and (Test-Path $nDir) -and (Get-Item $nDir).PSIsContainer) {
                            Write-AppLog "[更新] 二重ネストフォルダを修復: $nDir" "INFO"
                            $cItems = Get-ChildItem -Path $nDir
                            foreach ($ci in $cItems) {
                                $targetCi = Join-Path $pDir $ci.Name
                                if (-not (Test-Path $targetCi)) {
                                    Move-Item -Path $ci.FullName -Destination $targetCi -Force
                                }
                            }
                            Remove-Item -Path $nDir -Recurse -Force -ErrorAction SilentlyContinue
                        }
                    }

                    if (& $verifyApplied) {
                        Write-AppLog "✔ GitHub アーカイブからの最新コード反映が完了しました！" "INFO"
                        $updateSuccess = $true
                    }
                }
            } catch {
                Write-AppLog "[更新] ZIP 更新中に例外 $($_.Exception.GetType().Name): $($_.Exception.Message) / 位置: $($_.InvocationInfo.PositionMessage)" "ERROR"
            } finally {
                # クリーンアップ
                Remove-Item -Path $tempZip -Force -ErrorAction SilentlyContinue
                Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        if (-not $updateSuccess) {
            if ($expectedVer) { Set-UpdateFailedVersion "$expectedVer" }
            Write-AppLog "[更新] 失敗: 最新版を反映できませんでした (経過 $($updateSw.ElapsedMilliseconds)ms)。launcher.log の [更新] / [Git] 行を確認してください。" "ERROR"
            Write-AppLog "[更新] 考えられる原因: スマートアプリコントロール/セキュリティ製品のブロック、ファイルのロック、ネットワーク制限、git origin の不一致" "ERROR"
            Write-AppLog "[更新] ログファイル: $LogFile" "ERROR"
        } else {
            Set-UpdateFailedVersion $null
            Write-AppLog "[更新] 成功 (経過 $($updateSw.ElapsedMilliseconds)ms)" "INFO"
        }

        if ($btnUpdateApp) { $btnUpdateApp.IsEnabled = $true }
        if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
        Set-UIState "停止中" $brushGray $true $false

        if (-not $updateSuccess) {
            try {
                [void][System.Windows.MessageBox]::Show("アップデートを反映できませんでした。`r`n`r`n原因の例: スマートアプリコントロール/セキュリティ製品によるブロック、ネットワーク制限、ファイルのロック。`r`n`r`n詳細は次のログファイルを確認し、サポートに送ってください:`r`n$LogFile", "本体アップデート失敗 - hayamimi", [System.Windows.MessageBoxButton]::OK, [System.Windows.MessageBoxImage]::Warning)
            } catch {}
        }

        if ($updateSuccess) {
            # 取得・展開されたファイルから Zone.Identifier (Mark of the Web) を除去
            Unblock-ProjectFiles -RootDir $ProjectRoot

            # 既存の .venv に対する依存パッケージの更新確認 (スマートアプリコントロール SAC 安全フォールバック付き)
            $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
            $reqFile = Join-Path $ProjectRoot "requirements.txt"
            if ((Test-Path $venvPython) -and (Test-Path $reqFile)) {
                Write-AppLog "仮想環境 (.venv) の依存パッケージ更新を確認・適用しています..." "INFO"
                $pipDone = $false
                $uvCmd = Get-SafeUvCommand
                if ($uvCmd) {
                    try {
                        $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
                        $pinfoPip.FileName = $uvCmd
                        $pinfoPip.Arguments = "pip install -r `"$reqFile`" --python `"$venvPython`""
                        $pinfoPip.WorkingDirectory = $ProjectRoot
                        $pinfoPip.RedirectStandardOutput = $true
                        $pinfoPip.RedirectStandardError = $true
                        $pinfoPip.UseShellExecute = $false
                        $pinfoPip.CreateNoWindow = $true
                        $pinfoPip.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                        $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
                        Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[依存更新]"
                        if ($procPip.ExitCode -eq 0) { $pipDone = $true }
                    } catch {
                        Write-AppLog "uv による依存更新が制限されたため、標準 pip に切り替えます: $_" "WARN"
                    }
                }
                if (-not $pipDone) {
                    try {
                        Unblock-File -LiteralPath $venvPython -ErrorAction SilentlyContinue
                        $pinfoPip = [System.Diagnostics.ProcessStartInfo]::new()
                        $pinfoPip.FileName = $venvPython
                        $pinfoPip.Arguments = "-B -m pip install -r `"$reqFile`""
                        $pinfoPip.WorkingDirectory = $ProjectRoot
                        $pinfoPip.RedirectStandardOutput = $true
                        $pinfoPip.RedirectStandardError = $true
                        $pinfoPip.UseShellExecute = $false
                        $pinfoPip.CreateNoWindow = $true
                        $pinfoPip.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                        $procPip = [System.Diagnostics.Process]::Start($pinfoPip)
                        Wait-ProcessWithUiPump -Proc $procPip -LogPrefix "[依存更新]"
                        $pipDone = $true
                    } catch {
                        Write-AppLog "依存パッケージ自動更新をスキップしました: $_" "WARN"
                    }
                }
                Unblock-ProjectFiles -RootDir $ProjectRoot
                Write-AppLog "✔ 依存パッケージの同期が完了しました。" "INFO"
            }

            $restartMsg = "最新のソースコードを取得しました！`r`n`r`nランチャーGUIを最新版で再起動しますか？"
            if ($script:CurrentEngineMode -eq "Wslc") {
                $restartMsg += "`r`n`r`n※ 再起動後、WSL Container の起動時にコンテナイメージも自動で最新版へ更新されます。"
            }
            $askRestart = Show-AppConfirm -Message $restartMsg -Title "本体更新の完了 - hayamimi"
            if ($askRestart -eq [System.Windows.MessageBoxResult]::Yes) {
                Write-AppLog "ランチャーを再起動して最新コードを適用します..." "INFO"
                try {
                    # スマートアプリコントロール (SAC) 対策: 未署名 VBScript (wscript.exe) はブロックされるため絶対に使用しない。
                    # 現在起動に成功している PowerShell プロセス自身で直接新しいランチャーを起動する。
                    $currentPs = $null
                    try {
                        $currentPs = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
                    } catch {}
                    if (-not $currentPs -or -not (Test-Path $currentPs)) {
                        $currentPs = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh.exe" } else { "powershell.exe" }
                    }
                    Start-Process -FilePath $currentPs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptDir\launcher_gui.ps1`""
                } catch {
                    $startBat = Join-Path $ProjectRoot "start.bat"
                    if (Test-Path $startBat) {
                        Start-Process "cmd.exe" -ArgumentList "/c `"$startBat`""
                    }
                }
                Safe-CloseWindow
                return
            }
        }
    } catch {
        Write-AppLog "本体アップデート処理中にエラーが発生しました: $($_.Exception.GetType().Name): $($_.Exception.Message) / 位置: $($_.InvocationInfo.PositionMessage)" "ERROR"
        if ($script:LastRemoteVer) { Set-UpdateFailedVersion "$($script:LastRemoteVer)" }
        Set-UIState "エラー" $brushRed $true $false
        if ($btnUpdateApp) { $btnUpdateApp.IsEnabled = $true }
        if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
    }
}

# ビルド監視用タイマー (安全なイベント駆動方式 & バッチログ出力)
$buildTimer = [System.Windows.Threading.DispatcherTimer]::new()
$buildTimer.Interval = [TimeSpan]::FromMilliseconds(500)

$buildTimer.Add_Tick({
    try {
        # 1. ビルドログの読み込みとGUIリアルタイム反映 (ロック共有で安全読み取り & バッチ出力)
        if (Test-Path $script:BuildLogFile) {
            $lines = Read-FileSharedLines -FilePath $script:BuildLogFile
            if ($lines.Length -gt $script:LastBuildLogLineCount) {
                $batch = [System.Collections.Generic.List[string]]::new()
                for ($i = $script:LastBuildLogLineCount; $i -lt $lines.Length; $i++) {
                    $line = $lines[$i]
                    if ($line.Trim() -and $line -notmatch "^# hayamimi build log") {
                        $batch.Add("[ビルド] $line")
                    }
                }
                $script:LastBuildLogLineCount = $lines.Length
                if ($batch.Count -gt 0) {
                    Write-AppLogBatch -Messages $batch -Level "INFO"
                }
            }
        }

        # 2. プロセス終了チェック
        if ($script:ProcBuild -and $script:ProcBuild.HasExited) {
            $buildTimer.Stop()

            # 最後のログを読み切る
            Start-Sleep -Milliseconds 200
            if (Test-Path $script:BuildLogFile) {
                $lines = Read-FileSharedLines -FilePath $script:BuildLogFile
                if ($lines.Length -gt $script:LastBuildLogLineCount) {
                    $batch = [System.Collections.Generic.List[string]]::new()
                    for ($i = $script:LastBuildLogLineCount; $i -lt $lines.Length; $i++) {
                        $line = $lines[$i]
                        if ($line.Trim() -and $line -notmatch "^# hayamimi build log") {
                            $batch.Add("[ビルド] $line")
                        }
                    }
                    $script:LastBuildLogLineCount = $lines.Length
                    if ($batch.Count -gt 0) {
                        Write-AppLogBatch -Messages $batch -Level "INFO"
                    }
                }
            }

            $exitCode = $script:ProcBuild.ExitCode
            if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
            if ($btnUpdateWsl) { $btnUpdateWsl.IsEnabled = $true }

            if ($exitCode -eq 0) {
                Write-ContainerImageStamp -Fingerprint $script:PendingBuildFingerprint
                $script:PendingBuildFingerprint = $null
                Write-AppLog "✔ コンテナイメージ ($ImageName) の構築が正常に完了しました！" "INFO"
                Write-AppLog "=========================================="
                Set-UIState "停止中" $brushGray $true $false
                Update-EngineBannerState | Out-Null
                if ($script:BuildAutoStart) {
                    Write-AppLog "コンテナの起動処理へ自動移行します..."
                    Start-HayamimiContainer
                }
            } else {
                $script:PendingBuildFingerprint = $null
                Write-AppLog "コンテナイメージのビルドに失敗しました (ExitCode: $exitCode)" "ERROR"
                Set-UIState "ビルド失敗" $brushRed $true $false

                # ビルドログの内容から原因を自動診断
                $buildLogContent = ""
                if (Test-Path $script:BuildLogFile) {
                    try {
                        $buildLogContent = [System.IO.File]::ReadAllText($script:BuildLogFile, [System.Text.Encoding]::UTF8)
                    } catch {}
                }

                if ($buildLogContent -match "HCS_E_SERVICE_NOT_AVAILABLE|0x80370102|必要な機能がインストールされていない") {
                    Write-AppLog "==========================================" "ERROR"
                    Write-AppLog "【エラー原因】Windows 仮想化基盤サービス (HCS: Host Compute Service) が未起動です。" "ERROR"
                    Write-AppLog "【最も多い原因】WSL や仮想化機能をインストールした直後で、PC の再起動が行われていません。" "WARN"
                    Write-AppLog "【対処手順 1】PC を再起動してください。再起動後に自動的に本エラーは解消されます。" "WARN"
                    Write-AppLog "【対処手順 2】PC 再起動後も同じ場合は、BIOS で CPU 仮想化支援 (VT-x / AMD-V) を有効化してください。" "WARN"
                    Write-AppLog "==========================================" "ERROR"
                    Set-UIState "仮想化サービス未起動 (再起動が必要)" $brushRed $true $false

                    $hcsMsg = "【WSL 仮想化基盤エラー (HCS_E_SERVICE_NOT_AVAILABLE)】`r`n`r`n" +
                              "必要な仮想化機能が Windows 上で動作していないため、コンテナのビルドを開始できませんでした。`r`n`r`n" +
                              "■ 最も多い原因:`r`n" +
                              "WSL や仮想マシンプラットフォームを有効化した後、【PC の再起動】が行われていません。`r`n`r`n" +
                              "■ 解決手順:`r`n" +
                              "1. PC を再起動してください。`r`n" +
                              "2. 再起動後も改善しない場合は、BIOS/UEFI で CPU の仮想化支援機能（Intel VT-x または AMD SVM）が有効になっているかご確認ください。`r`n`r`n" +
                              "今すぐ管理者権限で仮想化機能 (VirtualMachinePlatform) の再適用を実行しますか？"

                    $askFix = Show-AppConfirm -Message $hcsMsg -Title "仮想化基盤エラーの解決案内 - hayamimi"
                    if ($askFix -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-InstallWslContainers | Out-Null
                    }
                }
            }
        }
    } catch {
        $buildTimer.Stop()
        Write-AppLog "ビルド監視中に例外が発生しました: $_" "ERROR"
        Set-UIState "エラー" $brushRed $true $false
        if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
    }
})

# ヘルスチェックタイマー (最大10分待機・初期化猶予付き異常終了検知)
$script:HealthCheckAttempts = 0
$script:AsrWaitStartAttempt = 0
$script:ContainerDeadCount = 0
$script:ReadyConsecutiveCount = 0
$healthTimer = [System.Windows.Threading.DispatcherTimer]::new()
$healthTimer.Interval = [TimeSpan]::FromMilliseconds(500)

$healthTimer.Add_Tick({
    $script:HealthCheckAttempts++

    # 1. 生存チェック & ログ同期 (毎秒)
    if ($script:HealthCheckAttempts % 2 -eq 0) {
        if ($script:CurrentEngineMode -eq "Venv") {
            Update-PythonLogFile -EchoToGui $true

            # Python プロセス生存チェック
            $isPythonAlive = Test-PythonRunning
            if ($script:ProcPython -and $script:ProcPython.HasExited) {
                $isPythonAlive = $false
            }

            if (-not $isPythonAlive -and $script:HealthCheckAttempts -gt 10) {
                $healthTimer.Stop()
                if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
                Update-PythonLogFile -EchoToGui $true
                Set-UIState "Python異常停止" $brushRed $true $false
                Write-AppLog "==========================================" "ERROR"
                Write-AppLog "エラー: Python プロセスが異常終了しました。" "ERROR"
                if (Test-Path $script:PythonLogFile) {
                    $pLines = Read-FileSharedLines -FilePath $script:PythonLogFile
                    $tailPLines = ($pLines | Where-Object { $_.Trim() } | Select-Object -Last 20) -join "`r`n"
                    if ($tailPLines) {
                        Write-AppLog "【Python 最終出力ログ】:`r`n$tailPLines" "ERROR"
                    }
                }
                Write-AppLog "詳細ログは logs/python.log および logs/launcher.log をご確認ください。" "ERROR"
                if ($ProjectRoot -match "OneDrive|Documents") {
                    Write-AppLog "【ヒント】OneDrive または保護されたフォルダー配下で実行された場合、Windows セキュリティの「コントロールされたフォルダー アクセス」によりブロックされた可能性があります。" "WARN"
                    Write-AppLog "Windows セキュリティ > ウイルスと脅威の防止 > ランサムウェアの防止 でアプリを許可するか、OneDrive 以外のローカルドライブへの配置をご検討ください。" "WARN"
                }
                Write-AppLog "==========================================" "ERROR"
                return
            }
        } else {
            Update-ContainerLogFile -EchoToGui $true

            $isRunning = Test-ContainerRunning
            if ($isRunning) {
                $script:ContainerDeadCount = 0
            } else {
                # 起動直後の最初の15秒間 (attempts <= 30) は状態遷移・起動ラグ猶予のため加算しない
                if ($script:HealthCheckAttempts -gt 30) {
                    $script:ContainerDeadCount++
                }
            }

            # 連続 5 回 (約 5 秒間連続) で非生存が確認された場合のみ異常終了と判定
            if ($script:ContainerDeadCount -ge 5) {
                $healthTimer.Stop()
                if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
                Update-ContainerLogFile -EchoToGui $true
                Set-UIState "コンテナ異常停止" $brushRed $true $false
                Write-AppLog "==========================================" "ERROR"
                Write-AppLog "エラー: コンテナ ($ContainerName) が異常終了しました。" "ERROR"

                # 1. コンテナの終了状態 (ExitCode / State) を取得
                try {
                    $pinfoInsp = [System.Diagnostics.ProcessStartInfo]::new()
                    $pinfoInsp.FileName = $script:WslcCmd
                    $pinfoInsp.Arguments = "inspect $ContainerName"
                    $pinfoInsp.RedirectStandardOutput = $true
                    $pinfoInsp.UseShellExecute = $false
                    $pinfoInsp.CreateNoWindow = $true
                    $procInsp = [System.Diagnostics.Process]::Start($pinfoInsp)
                    $inspRaw = $procInsp.StandardOutput.ReadToEnd()
                    $procInsp.WaitForExit(2000) | Out-Null
                    if ($inspRaw) {
                        if ($inspRaw -match '"ExitCode"\s*:\s*(\d+)') {
                            Write-AppLog "コンテナ終了コード (ExitCode): $($Matches[1])" "ERROR"
                        }
                        if ($inspRaw -match '"OOMKilled"\s*:\s*(true|false)') {
                            Write-AppLog "メモリ不足強制停止 (OOMKilled): $($Matches[1])" "ERROR"
                        }
                    }
                } catch {}

                # 2. コンテナの標準エラー・標準出力ログを取得して表示
                try {
                    $pinfoFinal = [System.Diagnostics.ProcessStartInfo]::new()
                    $pinfoFinal.FileName = $script:WslcCmd
                    $pinfoFinal.Arguments = "logs $ContainerName"
                    $pinfoFinal.RedirectStandardOutput = $true
                    $pinfoFinal.RedirectStandardError = $true
                    $pinfoFinal.UseShellExecute = $false
                    $pinfoFinal.CreateNoWindow = $true
                    $procFinal = [System.Diagnostics.Process]::Start($pinfoFinal)
                    $finalRaw = $procFinal.StandardOutput.ReadToEnd()
                    $finalErr = $procFinal.StandardError.ReadToEnd()
                    $procFinal.WaitForExit(2000) | Out-Null
                    
                    $combinedLogs = ($finalRaw + "`r`n" + $finalErr).Trim()
                    if ($combinedLogs) {
                        $tailLines = ($combinedLogs -split "[\r\n]+" | Where-Object { $_.Trim() } | Select-Object -Last 25) -join "`r`n"
                        if ($tailLines) {
                            Write-AppLog "【コンテナ終了時の最終出力ログ】:`r`n$tailLines" "ERROR"
                        }
                    }
                } catch {}
                Write-AppLog "詳細ログは logs/container.log および logs/launcher.log をご確認ください。" "ERROR"
                Write-AppLog "==========================================" "ERROR"
                return
            }
        }
    }

    # 2. 定期的なステータス表示更新 (10秒ごと)
    if ($script:HealthCheckAttempts % 20 -eq 0) {
        $elapsedSec = [int]($script:HealthCheckAttempts / 2)
        Set-UIState "準備中 (${elapsedSec}s)..." $brushOrange $false $true
        if ($elapsedSec % 30 -eq 0) {
            Write-AppLog "サーバー初期化中 (${elapsedSec}秒経過)... モデルロード完了までそのままお待ちください。" "INFO"
        }
    }

    # 3. サーバー疎通確認 (HTTP /config が 200 OK かつ WebSocket 8766 がリッスン中であることを検証)
    # ※ モデルロード完了後に server.controls がセットされ、初めて /config が 200 OK になる。
    #    この検証により「モデルロード中・サーバー未準備のフライング起動」を完全防止する。
    $isHttpReady = $false
    $isWsReady = $false
    $isAsrReady = $true

    try {
        $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:8833/config")
        $req.Timeout = 800
        $req.Method = "GET"
        $resp = $req.GetResponse()
        if ($resp) {
            $httpResp = [System.Net.HttpWebResponse]$resp
            if ($httpResp.StatusCode -eq [System.Net.HttpStatusCode]::OK) {
                $isHttpReady = $true
                # 選択中の日本語モデル (Haas-Ja / ReazonSpeech) の準備が終わるまでマイク画面を開かない
                $cfgReader = [System.IO.StreamReader]::new($httpResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
                $cfgJson = $cfgReader.ReadToEnd() | ConvertFrom-Json
                $cfgReader.Close()
                if ($cfgJson.asr_ready -eq $false) { $isAsrReady = $false }
            }
            $httpResp.Close()
        }
    } catch {}

    if ($isHttpReady) {
        try {
            # 8766 (WebSocket: モデルロード完了後に IngestServer が起動) のソケット疎通確認
            $tcpWs = [System.Net.Sockets.TcpClient]::new()
            $asyncWs = $tcpWs.BeginConnect("127.0.0.1", 8766, $null, $null)
            $connectedWs = $asyncWs.AsyncWaitHandle.WaitOne(600, $false)
            if ($connectedWs) {
                $tcpWs.EndConnect($asyncWs)
                $tcpWs.Close()
                $isWsReady = $true
            } else {
                $tcpWs.Close()
            }
        } catch {}
    }

    if ($isHttpReady -and $isWsReady -and -not $isAsrReady) {
        if (-not $script:AsrWaitStartAttempt) {
            $script:AsrWaitStartAttempt = $script:HealthCheckAttempts
            Write-AppLog "音声認識モデルを準備しています。完了後にマイク画面を開きます..." "INFO"
        }
        # 準備が長引いても起動全体のタイムアウトにはしない (字幕は ReazonSpeech で動いている)
        if (($script:HealthCheckAttempts - $script:AsrWaitStartAttempt) -ge 600 -or $script:HealthCheckAttempts -ge 1100) {
            Write-AppLog "音声認識モデルの準備が続いていますが、マイク画面を開きます。" "WARN"
            $isAsrReady = $true
        }
    }

    if ($isHttpReady -and $isWsReady -and $isAsrReady) {
        $script:ReadyConsecutiveCount++
    } else {
        $script:ReadyConsecutiveCount = 0
    }

    # 2回連続確認 (約1秒間安定稼働) で起動完了と判定
    if ($script:ReadyConsecutiveCount -ge 2) {
        $healthTimer.Stop()
        if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
        if ($script:CurrentEngineMode -eq "Venv") {
            Update-PythonLogFile -EchoToGui $true
        } else {
            Update-ContainerLogFile -EchoToGui $true
        }
        Set-UIState "稼働中 (8833 / 8766)" $brushGreen $false $true
        Write-AppLog "✔ サーバーの全モジュール（モデルロード/HTTP/WebSocket）の起動が完了しました！" "INFO"
        Write-AppLog "ブラウザ（MICページ）を開きます: $MicUrl" "INFO"

        # リスナーが完全に安定するまで 500ms 待機
        Start-Sleep -Milliseconds 500

        try {
            Start-Process $MicUrl -ErrorAction Stop
        } catch {
            cmd.exe /c start "" "$MicUrl"
        }
    } elseif ($script:HealthCheckAttempts -ge 1200) {
        # 10分 (1200 * 0.5s = 600s) 経過でタイムアウト
        $healthTimer.Stop()
        if ($initProgressBar) { $initProgressBar.Visibility = "Collapsed" }
        if ($script:CurrentEngineMode -eq "Venv") {
            Update-PythonLogFile -EchoToGui $true
        } else {
            Update-ContainerLogFile -EchoToGui $true
        }
        Set-UIState "待機タイムアウト" $brushRed $true $true
        Write-AppLog "サーバーの応答待機がタイムアウトしました (10分経過)。logs フォルダ内のログをご確認ください。" "ERROR"
    }
})

# 起動ボタン処理
$btnStart.Add_Click({
    try {
        if ($script:CurrentEngineMode -eq "Venv") {
            # Python venv モード (3.14 整合性確認 & 3.11 からの自動再構築)
            $isOk = Ensure-PythonVenvUpToDate
            if (-not $isOk) { return }
            Start-PythonVenvApp
        } else {
            # WSL Containers モード
            # 1. 仮想化基盤 (Hypervisor / BIOS VT-x / HCS) チェック
            $diag = Get-VirtualizationDiagnostic
            if (-not $diag.IsReady) {
                Update-EngineBannerState | Out-Null
                if ($diag.Reason -eq "BiosDisabled") {
                    Show-BiosVirtualizationGuide -Diag $diag
                    return
                } elseif ($diag.Reason -eq "HcsServiceUnavailable") {
                    $askHcs = Show-AppConfirm -Message "仮想化基盤サービス (HCS) が未準備です。`r`n`r`n【最も多い原因】`r`nWSL や仮想化機能のインストール後に【PCの再起動】が行われていません。`r`n`r`nPCを再起動してから再度お試しください。`r`n`r`n今すぐ仮想化機能の修復を実行しますか？" -Title "仮想化基盤の確認 - hayamimi"
                    if ($askHcs -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-InstallWslContainers | Out-Null
                    }
                    return
                } else {
                    $askVmp = Show-AppConfirm -Message "Windows の仮想化基盤 (VirtualMachinePlatform) が無効、またはPCの再起動待ちです。`r`n`r`n今すぐ全自動で仮想化基盤と WSL 3.0 を有効化しますか？`r`n(管理者権限の設定画面が開きます)" -Title "仮想化基盤の有効化 - hayamimi"
                    if ($askVmp -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-InstallWslContainers | Out-Null
                    }
                    return
                }
            }

            # 2. WSL Containers (wslc.exe) 存在確認
            $script:WslcCmd = Get-WslcCommand
            if (-not $script:WslcCmd) {
                Update-EngineBannerState | Out-Null
                Set-UIState "WSL3 未検出" $brushOrange $true $false
                Write-AppLog "【案内】WSL 3.0 / WSL Containers (wslc.exe) が未インストールです。" "WARN"

                $msgRes = Show-AppConfirm -Message "hayamimi を動かすには WSL 3.0 (WSL Containers) が必要です。`r`n`r`n今すぐ自動でインストールを開始しますか？" -Title "WSL 3.0 の自動インストール - hayamimi"
                if ($msgRes -eq [System.Windows.MessageBoxResult]::Yes) {
                    $installed = Invoke-InstallWslContainers
                    if (-not $installed) { return }
                } else {
                    return
                }
            }

            # 3. コンテナイメージの存在・世代確認 (未構築または旧バージョンの場合は自動取得/更新して起動)
            $imgState = Test-ContainerImageUpToDate
            if (-not $imgState.upToDate) {
                $preferPull = ($imgState.reason -ne "source_changed")
                if ($imgState.reason -eq "no_image") {
                    Write-AppLog "【初回検知】hayamimi コンテナイメージが未取得です。Docker Hub から取得（または自動ビルド）します..." "INFO"
                    Invoke-BuildContainerImage -Force $false -AutoStart $true -PreferPull $true | Out-Null
                } else {
                    Write-AppLog "【自動更新】コンテナイメージが旧バージョン (理由: $($imgState.reason) / 現: v$($imgState.currentVer)) のため、最新イメージを取得・更新してから起動します..." "INFO"
                    Invoke-BuildContainerImage -Force $true -AutoStart $true -PreferPull $preferPull | Out-Null
                }
                return
            }

            # 4. 通常起動
            Start-HayamimiContainer
        }
    } catch {
        Write-AppLog "起動ボタン処理エラー: $_" "ERROR"
        Set-UIState "エラー" $brushRed $true $false
    }
})

# 本体アップデートボタン処理 (GitHubからの最新コード取得)
if ($btnUpdateApp) {
    $btnUpdateApp.Add_Click({
        $hasNew = Test-AppUpdate -PromptUser
        if (-not $hasNew) {
            $ask = Show-AppConfirm -Message "現在は最新バージョン (v$script:AppVersion) です。`r`n`r`nGitHub からソースコードを再取得（強制更新）しますか？" -Title "本体アップデート - hayamimi"
            if ($ask -eq [System.Windows.MessageBoxResult]::Yes) {
                Invoke-UpdateAppCode -AutoConfirm
            }
        }
    })
}

# 再構築・リビルドボタン処理
if ($btnRebuild) {
    $btnRebuild.Add_Click({
        try {
            if ($script:CurrentEngineMode -eq "Venv") {
                if ($script:CurrentDeviceMode -eq "Gpu") {
                    $confirm = Show-AppConfirm -Message "GPU (CUDA) 仮想環境 (.venv_gpu) を再セットアップしますか？`r`n`r`n※ PyTorch cu128, faster-whisper, peft 等を再インストールします。" -Title "GPU環境セットアップ - hayamimi"
                    if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-SetupGpuVenv -ForceRecreate $true | Out-Null
                    }
                } else {
                    $confirm = Show-AppConfirm -Message "Python venv 環境の依存パッケージ (requirements.txt) を再セットアップしますか？" -Title "環境セットアップ - hayamimi"
                    if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
                        Invoke-SetupPythonVenv -ForceRecreate $false | Out-Null
                    }
                }
            } else {
                $confirm = Show-AppConfirm -Message "最新のコンテナイメージを取得・更新（Docker Hub 優先、必要に応じてローカルビルド）しますか？`r`n`r`n※ 実行には数分かかる場合があります。" -Title "コンテナの更新 - hayamimi"
                if ($confirm -eq [System.Windows.MessageBoxResult]::Yes) {
                    $imgState = Test-ContainerImageUpToDate
                    $preferPull = ($imgState.reason -ne "source_changed")
                    Invoke-BuildContainerImage -Force $true -AutoStart $false -PreferPull $preferPull | Out-Null
                }
            }
        } catch {
            Write-AppLog "再構築処理中にエラーが発生しました: $_" "ERROR"
            Set-UIState "エラー" $brushRed $true $false
            if ($btnRebuild) { $btnRebuild.IsEnabled = $true }
        }
    })
}

# 再起動ボタン処理 (残留プロセス解放・クリーンアップ付き)
if ($btnRestart) {
    $btnRestart.Add_Click({
        Invoke-RestartApp
    })
}

# --- 終了時 辞書自動メンテナンス確認ダイアログ & シャットダウンフロー ---
$script:MaintenanceExitChoice = "CANCEL"

function Show-MaintenanceExitDialog {
    param(
        [int]$PendingVideosCount = 0,
        [int]$StaleRulesCount = 0
    )

    $script:MaintenanceExitChoice = "CANCEL"

    $dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="辞書メンテナンス確認 - hayamimi"
        Width="510" SizeToContent="Height"
        WindowStartupLocation="CenterOwner"
        WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="NoResize" ShowInTaskbar="False">
    <Border Background="#0F172A" BorderBrush="#334155" BorderThickness="1.5" CornerRadius="12" Margin="10">
        <Border.Effect>
            <DropShadowEffect BlurRadius="24" ShadowDepth="4" Opacity="0.6" Color="#000000"/>
        </Border.Effect>
        <Grid Margin="24">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <!-- ヘッダー (ドラッグ移動可能) -->
            <Grid x:Name="DlgHeader" Grid.Row="0" Margin="0,0,0,16" Background="Transparent" Cursor="SizeAll">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" Background="#0369A1" CornerRadius="8" Width="40" Height="40" Margin="0,0,14,0">
                    <TextBlock Text="🛠️" FontSize="20" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock Text="辞書の自動更新・整理の確認" FontSize="16" FontWeight="Bold" Foreground="#F8FAFC"/>
                    <TextBlock Text="未処理の自動学習・整理キューがあります" FontSize="12" Foreground="#94A3B8" Margin="0,2,0,0"/>
                </StackPanel>
            </Grid>

            <!-- プロンプトパネル (通常時) -->
            <StackPanel x:Name="PanelPrompt" Grid.Row="1">
                <TextBlock Text="最新のYouTube動画からの語彙学習、および180日以上未ヒットの古いルールの休眠化を安全に実行できます。終了前にメンテナンスを実行しますか？"
                           FontSize="13" Foreground="#CBD5E1" TextWrapping="Wrap" LineHeight="19" Margin="0,0,0,14"/>
                
                <Border Background="#1E293B" BorderBrush="#334155" BorderThickness="1" CornerRadius="8" Padding="14" Margin="0,0,0,16">
                    <StackPanel>
                        <Grid Margin="0,0,0,8">
                            <TextBlock Text="🎥 新着動画からの語彙抽出・マージ" FontSize="13" Foreground="#E2E8F0"/>
                            <TextBlock x:Name="TxtPendingVideos" Text="0 件" FontSize="13" FontWeight="Bold" Foreground="#38BDF8" HorizontalAlignment="Right"/>
                        </Grid>
                        <Grid>
                            <TextBlock Text="📦 180日未ヒットルールの休眠化整理" FontSize="13" Foreground="#E2E8F0"/>
                            <TextBlock x:Name="TxtStaleRules" Text="0 件" FontSize="13" FontWeight="Bold" Foreground="#F59E0B" HorizontalAlignment="Right"/>
                        </Grid>
                    </StackPanel>
                </Border>

                <!-- ボタンエリア -->
                <StackPanel Orientation="Vertical">
                    <Button x:Name="BtnMaintainAndExit" Height="42" Margin="0,0,0,8" Cursor="Hand"
                            Background="#0284C7" Foreground="#FFFFFF" BorderThickness="0">
                        <Button.Resources>
                            <Style TargetType="Border">
                                <Setter Property="CornerRadius" Value="8"/>
                            </Style>
                        </Button.Resources>
                        <StackPanel Orientation="Horizontal" HorizontalAlignment="Center">
                            <TextBlock Text="🔧" FontSize="15" Margin="0,0,8,0" VerticalAlignment="Center"/>
                            <TextBlock Text="メンテナンスを実行して終了 (推奨)" FontSize="13.5" FontWeight="Bold" VerticalAlignment="Center"/>
                        </StackPanel>
                    </Button>

                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="10"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Button x:Name="BtnImmediateExit" Grid.Column="0" Height="36" Cursor="Hand"
                                Background="#334155" Foreground="#F1F5F9" BorderThickness="0">
                            <Button.Resources>
                                <Style TargetType="Border">
                                    <Setter Property="CornerRadius" Value="6"/>
                                </Style>
                            </Button.Resources>
                            <TextBlock Text="⚡ 今すぐ終了" FontSize="12.5" FontWeight="SemiBold"/>
                        </Button>
                        <Button x:Name="BtnCancelExit" Grid.Column="2" Height="36" Cursor="Hand"
                                Background="Transparent" Foreground="#94A3B8" BorderBrush="#475569" BorderThickness="1">
                            <Button.Resources>
                                <Style TargetType="Border">
                                    <Setter Property="CornerRadius" Value="6"/>
                                </Style>
                            </Button.Resources>
                            <TextBlock Text="キャンセル" FontSize="12.5"/>
                        </Button>
                    </Grid>
                </StackPanel>
            </StackPanel>

            <!-- プログレスパネル (実行中) -->
            <StackPanel x:Name="PanelProgress" Grid.Row="2" Visibility="Collapsed" Margin="0,4,0,4">
                <TextBlock x:Name="TxtProgressStatus" Text="辞書の自動メンテナンスを実行中..." FontSize="13.5" Foreground="#38BDF8" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <ProgressBar x:Name="PbMaintenance" Height="8" IsIndeterminate="True" Background="#1E293B" Foreground="#0284C7" BorderThickness="0" Margin="0,0,0,12">
                    <ProgressBar.Resources>
                        <Style TargetType="Border">
                            <Setter Property="CornerRadius" Value="4"/>
                        </Style>
                    </ProgressBar.Resources>
                </ProgressBar>
                <TextBlock x:Name="TxtProgressDetail" Text="新着動画から語彙を抽出・自動マージしています..." FontSize="12" Foreground="#94A3B8" TextWrapping="Wrap"/>
            </StackPanel>
        </Grid>
    </Border>
</Window>
'@

    try {
        $dlg = [System.Windows.Markup.XamlReader]::Parse($dlgXaml)
        if ($window -and $window.IsVisible) {
            $dlg.Owner = $window
        }

        $header = $dlg.FindName("DlgHeader")
        $pPrompt = $dlg.FindName("PanelPrompt")
        $pProgress = $dlg.FindName("PanelProgress")
        $txtVideos = $dlg.FindName("TxtPendingVideos")
        $txtStale = $dlg.FindName("TxtStaleRules")
        $btnMaintain = $dlg.FindName("BtnMaintainAndExit")
        $btnExit = $dlg.FindName("BtnImmediateExit")
        $btnCancel = $dlg.FindName("BtnCancelExit")
        $txtStatus = $dlg.FindName("TxtProgressStatus")
        $txtDetail = $dlg.FindName("TxtProgressDetail")

        if ($txtVideos) { $txtVideos.Text = "$PendingVideosCount 件" }
        if ($txtStale) { $txtStale.Text = "$StaleRulesCount 件" }

        if ($header) {
            $header.Add_MouseLeftButtonDown({
                param($eventSender, $e)
                try { $dlg.DragMove() } catch {}
            })
        }

        # キャンセルボタン
        $btnCancel.Add_Click({
            $script:MaintenanceExitChoice = "CANCEL"
            $dlg.DialogResult = $false
            $dlg.Close()
        })

        # 今すぐ終了ボタン
        $btnExit.Add_Click({
            $script:MaintenanceExitChoice = "FORCE_EXIT"
            $dlg.DialogResult = $true
            $dlg.Close()
        })

        # メンテナンス実行ボタン
        $btnMaintain.Add_Click({
            $pPrompt.Visibility = "Collapsed"
            $pProgress.Visibility = "Visible"
            $txtStatus.Text = "辞書の自動メンテナンスを実行中..."
            $txtDetail.Text = "新着動画から語彙を抽出・自動マージしています..."

            # API 実行
            try {
                Invoke-RestMethod -Uri "http://localhost:8833/api/maintenance/run" -Method Post -ContentType "application/json" -Body "{}" -TimeoutSec 5 -ErrorAction SilentlyContinue | Out-Null
            } catch {
                Write-AppLog "メンテナンスAPIのキックに失敗しました: $_" "WARN"
            }

            # ポーリングタイマー
            # 注意: Tick ハンドラは生成元のスコープを捕捉しない (動的スコープ) ため、ローカル変数ではなく
            # 専用の $script: 変数で参照する。$pollTimer はメイン画面の定期ポーリングと同名なので使わないこと。
            $script:MaintPollTimer = [System.Windows.Threading.DispatcherTimer]::new()
            $script:MaintPollTimer.Interval = [TimeSpan]::FromMilliseconds(800)
            $script:maintPollElapsed = 0

            $script:MaintPollTimer.Add_Tick({
                $script:maintPollElapsed += 1
                try {
                    $st = Invoke-RestMethod -Uri "http://localhost:8833/api/maintenance/status" -Method Get -TimeoutSec 3 -ErrorAction Stop
                    if ($st) {
                        $msg = if ($st.message) { $st.message } elseif ($st.run_message) { $st.run_message } else { $null }
                        if ($msg) {
                            $txtDetail.Text = $msg
                        }
                        $isCompleted = ($st.status -eq "completed") -or (-not $st.running -and $script:maintPollElapsed -gt 2 -and ($st.last_result -or $st.pending_count -eq 0))
                        $isError = ($st.status -eq "error") -or ($st.error -and -not $st.running)

                        if ($isCompleted) {
                            $script:MaintPollTimer.Stop()
                            $txtStatus.Text = "✅ メンテナンスが完了しました"
                            $txtDetail.Text = if ($msg) { $msg } else { "最新の辞書ルールを保存しました。終了します..." }
                            $script:MaintCloseTimer = [System.Windows.Threading.DispatcherTimer]::new()
                            $script:MaintCloseTimer.Interval = [TimeSpan]::FromMilliseconds(700)
                            $script:MaintCloseTimer.Add_Tick({
                                $script:MaintCloseTimer.Stop()
                                $script:MaintenanceExitChoice = "MAINTAIN"
                                $dlg.DialogResult = $true
                                $dlg.Close()
                            })
                            $script:MaintCloseTimer.Start()
                            return
                        } elseif ($isError) {
                            $script:MaintPollTimer.Stop()
                            $txtStatus.Text = "⚠️ メンテナンス中にエラーが発生しました"
                            $txtDetail.Text = if ($st.error) { "$($st.error)。そのまま終了します..." } else { "エラーが発生したため、そのまま終了します..." }
                            $script:MaintCloseTimer = [System.Windows.Threading.DispatcherTimer]::new()
                            $script:MaintCloseTimer.Interval = [TimeSpan]::FromMilliseconds(1000)
                            $script:MaintCloseTimer.Add_Tick({
                                $script:MaintCloseTimer.Stop()
                                $script:MaintenanceExitChoice = "MAINTAIN"
                                $dlg.DialogResult = $true
                                $dlg.Close()
                            })
                            $script:MaintCloseTimer.Start()
                            return
                        }
                    }
                } catch {}

                # 最大 300 秒でタイムアウト (動画DLとGemini分析を考慮)
                if ($script:maintPollElapsed -gt 375) {
                    $script:MaintPollTimer.Stop()
                    $txtStatus.Text = "⏱️ メンテナンスがタイムアウトしました"
                    $txtDetail.Text = "処理を中断し、終了します..."
                    $script:MaintenanceExitChoice = "MAINTAIN"
                    $dlg.DialogResult = $true
                    $dlg.Close()
                }
            })
            $script:MaintPollTimer.Start()
        })

        $dlg.ShowDialog() | Out-Null
        return $script:MaintenanceExitChoice
    } catch {
        Write-AppLog "メンテナンス確認ダイアログの表示中にエラーが発生しました: $_" "WARN"
        return "FORCE_EXIT"
    }
}

$script:IsShuttingDown = $false

function Safe-CloseWindow {
    try {
        $script:IsClosing = $true
        if ($window -and $window.IsLoaded) {
            $window.Close()
        }
    } catch {}
}

function Invoke-ShutdownApp {
    param([bool]$Force = $false)

    if ($script:IsShuttingDown) { return }
    $script:IsShuttingDown = $true

    try {
        $isRunning = Test-AppRunning
        if (-not $isRunning -or $Force) {
            Safe-CloseWindow
            return
        }

        # 1. ASRリアルタイム統計をプロファイルへフラッシュ同期
        try {
            Invoke-RestMethod -Uri "http://localhost:8833/api/profiles/sync-stats" -Method Post -ContentType "application/json" -Body "{}" -TimeoutSec 2 -ErrorAction SilentlyContinue | Out-Null
        } catch {}

        # 2. メンテナンスキュー状態の確認
        $pendingVideos = 0
        $staleRules = 0
        try {
            $mStatus = Invoke-RestMethod -Uri "http://localhost:8833/api/maintenance/status" -Method Get -TimeoutSec 3 -ErrorAction SilentlyContinue

            # 起動直後等でスキャン中の場合は最大2秒間完了を待機
            $waitCount = 0
            while ($mStatus -and $mStatus.scanning -and $waitCount -lt 4) {
                Start-Sleep -Milliseconds 500
                $mStatus = Invoke-RestMethod -Uri "http://localhost:8833/api/maintenance/status" -Method Get -TimeoutSec 2 -ErrorAction SilentlyContinue
                $waitCount++
            }

            if ($mStatus) {
                if ($null -ne $mStatus.pending_count) {
                    $pendingVideos = [int]$mStatus.pending_count
                } elseif ($null -ne $mStatus.total_pending_videos) {
                    $pendingVideos = [int]$mStatus.total_pending_videos
                } elseif ($null -ne $mStatus.pending_videos) {
                    $pendingVideos = [int]@($mStatus.pending_videos).Count
                }

                if ($null -ne $mStatus.stale_rules_count) {
                    $staleRules = [int]$mStatus.stale_rules_count
                } elseif ($null -ne $mStatus.total_stale_rules) {
                    $staleRules = [int]$mStatus.total_stale_rules
                }
            }
        } catch {}

        # 3. キューがある場合はユーザー選択ダイアログを表示
        if ($pendingVideos -gt 0 -or $staleRules -gt 0) {
            $choice = Show-MaintenanceExitDialog -PendingVideosCount $pendingVideos -StaleRulesCount $staleRules
            if ($choice -eq "CANCEL") {
                $script:IsShuttingDown = $false
                return
            }
        } else {
            Write-AppLog "終了前メンテナンス確認: 未処理の学習・整理キューはありませんでした (即時終了)"
        }

        # 4. サービスの安全停止
        if ($healthTimer -and $healthTimer.IsEnabled) { $healthTimer.Stop() }
        Set-UIState "停止処理中..." $brushOrange $false $false

        if ($script:CurrentEngineMode -eq "Venv") {
            Stop-PythonVenvApp
        } else {
            Stop-HayamimiContainer
        }

        Cleanup-ResidualProcesses -LogOutput $false

        Safe-CloseWindow
    } catch {
        Write-AppLog "終了処理中にエラーが発生しました: $_" "ERROR"
        Safe-CloseWindow
    }
}

# 終了ボタン処理
$btnStop.Add_Click({
    Invoke-ShutdownApp
})

# 実行基盤ラジオボタン処理 (稼働中安全停止確認付き)
if ($rbModeVenv) {
    $rbModeVenv.Add_Checked({
        if ($script:IsInitializing) { return }
        Invoke-EngineModeSwitch -TargetMode "Venv" -TargetRb $rbModeVenv -OtherRb $rbModeWslc
    })
}
if ($rbModeWslc) {
    $rbModeWslc.Add_Checked({
        if ($script:IsInitializing) { return }
        Invoke-EngineModeSwitch -TargetMode "Wslc" -TargetRb $rbModeWslc -OtherRb $rbModeVenv
    })
}

# 推論デバイスラジオボタン処理 (稼働中安全停止確認付き)
if ($rbDeviceCpu) {
    $rbDeviceCpu.Add_Checked({
        if ($script:IsInitializing) { return }
        Invoke-DeviceModeSwitch -TargetMode "Cpu" -TargetRb $rbDeviceCpu -OtherRb $rbDeviceNpu
    })
}
if ($rbDeviceNpu) {
    $rbDeviceNpu.Add_Checked({
        if ($script:IsInitializing) { return }
        Invoke-DeviceModeSwitch -TargetMode "Npu" -TargetRb $rbDeviceNpu -OtherRb $rbDeviceCpu
    })
}
if ($rbDeviceGpu) {
    $rbDeviceGpu.Add_Checked({
        if ($script:IsInitializing) { return }
        Invoke-DeviceModeSwitch -TargetMode "Gpu" -TargetRb $rbDeviceGpu -OtherRb $rbDeviceCpu
    })
}

# 常設 WSL 3.0 セットアップボタンの処理
if ($btnInstallWslAlways) {
    $btnInstallWslAlways.Add_Click({
        try {
            Invoke-InstallWslContainers | Out-Null
            Update-EngineBannerState | Out-Null
        } catch {
            Write-AppLog "WSL3 セットアップ処理エラー: $_" "ERROR"
        }
    })
}

# Python 環境セットアップボタンの処理
if ($btnSetupEnv) {
    $btnSetupEnv.Add_Click({
        Invoke-SetupPythonVenv | Out-Null
    })
}

# BIOS 設定ガイドボタンの処理
if ($btnBiosGuide) {
    $btnBiosGuide.Add_Click({
        try {
            Show-BiosVirtualizationGuide -Diag (Get-VirtualizationDiagnostic)
        } catch {
            Write-AppLog "BIOS ガイド表示エラー: $_" "ERROR"
        }
    })
}

# WSL & 仮想化 自動セットアップ / Python セットアップ ボタンの処理
if ($btnUpdateWsl) {
    $btnUpdateWsl.Add_Click({
        try {
            if ($script:CurrentEngineMode -eq "Venv") {
                Invoke-SetupPythonVenv | Out-Null
            } else {
                if ($script:WslcBannerAction -eq "BuildImage") {
                    Invoke-BuildContainerImage -Force $false -AutoStart $false -PreferPull $true | Out-Null
                } elseif ($script:WslcBannerAction -eq "RebuildImage") {
                    $imgState = Test-ContainerImageUpToDate
                    $preferPull = ($imgState.reason -ne "source_changed")
                    Invoke-BuildContainerImage -Force $true -AutoStart $false -PreferPull $preferPull | Out-Null
                } else {
                    Invoke-InstallWslContainers | Out-Null
                    Update-EngineBannerState | Out-Null
                }
            }
        } catch {
            Write-AppLog "セットアップ処理エラー: $_" "ERROR"
        }
    })
}

# クイックリンク
$btnOpenMic.Add_Click({ Start-Process $MicUrl })
$btnOpenObs.Add_Click({ Start-Process $ObsUrl })
$btnOpenDashboard.Add_Click({ Start-Process $DashboardUrl })
if ($btnOpenProfile) {
    $btnOpenProfile.Add_Click({ Start-Process $ProfileUrl })
}
if ($btnOpenOverlay) {
    $btnOpenOverlay.Add_Click({
        $overlayScript = Join-Path $ScriptDir "desktop_overlay.ps1"
        if (Test-Path -LiteralPath $overlayScript) {
            $pwshBin = $null
            try { $pwshBin = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName } catch {}
            if (-not $pwshBin -or -not (Test-Path -LiteralPath $pwshBin)) { $pwshBin = "pwsh.exe" }
            Start-Process -FilePath $pwshBin -ArgumentList "-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$overlayScript`""
            Write-AppLog "🖥️ デスクトップ透過字幕オーバーレイを起動しました。" "INFO"
        } else {
            Write-AppLog "desktop_overlay.ps1 が見つかりません: $overlayScript" "WARN"
        }
    })
}
$btnClearLog.Add_Click({ $logTextBox.Clear() })

if ($btnOpenPythonLog) {
    $btnOpenPythonLog.Add_Click({
        if (Test-Path $script:PythonLogFile) {
            # Windows 11 メモ帳の旧 TabState キャッシュ (UTF-16LE 誤認タブ) をクリーンアップ
            try {
                $tabFiles = Get-ChildItem -Path "$env:LOCALAPPDATA\Packages\Microsoft.WindowsNotepad*\LocalState\TabState\*.bin" -ErrorAction SilentlyContinue
                $targetBytes = [System.Text.Encoding]::Unicode.GetBytes("python.log")
                foreach ($tf in $tabFiles) {
                    if ($tf.Name -notmatch "\.0\.bin$|\.1\.bin$") {
                        $raw = [System.IO.File]::ReadAllBytes($tf.FullName)
                        $found = $false
                        for ($k = 0; $k -le ($raw.Length - $targetBytes.Length); $k++) {
                            $match = $true
                            for ($j = 0; $j -lt $targetBytes.Length; $j++) {
                                if ($raw[$k + $j] -ne $targetBytes[$j]) { $match = $false; break }
                            }
                            if ($match) { $found = $true; break }
                        }
                        if ($found) {
                            $baseId = $tf.Name.Split('.')[0]
                            Remove-Item -Path (Join-Path $tf.DirectoryName "$baseId*") -Force -ErrorAction SilentlyContinue
                        }
                    }
                }
            } catch {}
            Start-Process $script:PythonLogFile
        } else {
            Write-AppLog "python.log はまだ生成されていません。" "WARN"
        }
    })
}
$btnOpenContainerLog.Add_Click({
    if (Test-Path $ContainerLogFile) {
        Start-Process $ContainerLogFile
    } else {
        Write-AppLog "container.log はまだ生成されていません。" "WARN"
    }
})
$btnOpenLauncherLog.Add_Click({
    if (Test-Path $LogFile) {
        Start-Process $LogFile
    }
})
$btnOpenLogsDir.Add_Click({
    if (Test-Path $LogsDir) {
        Start-Process "explorer.exe" $LogsDir
    }
})

# ウィンドウクローズ処理
$script:IsClosing = $false
$window.Add_Closing({
    param($eventSender, $e)
    if ($script:IsClosing) { return }

    if (Test-PythonRunning -or Test-ContainerRunning) {
        $e.Cancel = $true
        Invoke-ShutdownApp
        return
    }

    # 終了直前に最新のランチャー設定 (実行基盤 & 推論設定) を確実に永続化
    try {
        Save-LauncherConfig -EngineMode $script:CurrentEngineMode -DeviceMode $script:CurrentDeviceMode
    } catch {}

    $script:IsClosing = $true
    if ($updateCheckTimer -and $updateCheckTimer.IsEnabled) {
        $updateCheckTimer.Stop()
    }
    if ($buildTimer -and $buildTimer.IsEnabled) {
        $buildTimer.Stop()
    }
    if ($script:ProcBuild -and -not $script:ProcBuild.HasExited) {
        try { $script:ProcBuild.Kill() } catch {}
    }
})

# 定期ポーリングタイマー (ログ同期 & 稼働チェック)
$pollTimer = [System.Windows.Threading.DispatcherTimer]::new()
$pollTimer.Interval = [TimeSpan]::FromSeconds(3)
$pollTimer.Add_Tick({
    if (-not $healthTimer.IsEnabled -and -not $script:IsClosing) {
        $isRunning = Test-AppRunning
        if ($isRunning) {
            if ($script:CurrentEngineMode -eq "Venv") {
                Update-PythonLogFile -EchoToGui $true
            } else {
                Update-ContainerLogFile -EchoToGui $true
            }
            if ($statusText.Text -notmatch "稼働中") {
                Set-UIState "稼働中 (8833 / 8766)" $brushGreen $false $true
            }
        } elseif (-not $isRunning -and $statusText.Text -match "稼働中") {
            Set-UIState "停止中" $brushGray $true $false
        }

        # 外部プロセス (デスクトップ字幕など) が launcher.log に追記した新着ログを GUI コンソールに反映
        try {
            if (Test-Path $LogFile) {
                $fi = Get-Item $LogFile
                if ($null -eq $script:LastLauncherLogPos) {
                    $script:LastLauncherLogPos = $fi.Length
                } elseif ($fi.Length -gt $script:LastLauncherLogPos) {
                    $fs = [System.IO.FileStream]::new($LogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                    $fs.Seek($script:LastLauncherLogPos, [System.IO.SeekOrigin]::Begin) | Out-Null
                    $sr = [System.IO.StreamReader]::new($fs, [System.Text.Encoding]::UTF8)
                    $newText = $sr.ReadToEnd()
                    $script:LastLauncherLogPos = $fs.Position
                    $sr.Dispose()
                    $fs.Dispose()

                    if (-not [string]::IsNullOrWhiteSpace($newText)) {
                        $lines = $newText -split "`r?`n"
                        foreach ($l in $lines) {
                            if ($l -match "\[デスクトップ字幕\]") {
                                if ($logTextBox -and $logScrollViewer) {
                                    $timeMatch = [regex]::Match($l, "\[(\d{4}-\d{2}-\d{2}\s+)?(\d{2}:\d{2}:\d{2})\]")
                                    $timePrefix = if ($timeMatch.Success) { "[" + $timeMatch.Groups[2].Value + "] " } else { "" }
                                    $cleanMsg = $l -replace "^\[.*?\]\s*\[.*?\]\s*", ""
                                    $logTextBox.AppendText("$timePrefix$cleanMsg`r`n")
                                    Trim-LogTextBox
                                    $logScrollViewer.ScrollToEnd()
                                }
                            }
                        }
                    }
                } elseif ($fi.Length -lt $script:LastLauncherLogPos) {
                    $script:LastLauncherLogPos = 0
                }
            }
        } catch {}
    }
})

# ログファイルの事前初期化
if (-not (Test-Path $ContainerLogFile)) {
    try {
        [System.IO.File]::WriteAllText($ContainerLogFile, "# hayamimi コンテナログ`r`n# コンテナ起動時に自動記録されます。`r`n", [System.Text.Encoding]::UTF8)
    } catch {}
}
if (-not (Test-Path $script:PythonLogFile)) {
    try {
        [System.IO.File]::WriteAllText($script:PythonLogFile, "# hayamimi Pythonログ`r`n# Python venv 起動時に自動記録されます。`r`n", [System.Text.Encoding]::UTF8)
    } catch {}
}

# 初期化処理
$script:IsInitializing = $true

# 1. 実行基盤の初期化 & 復元
$initMode = Get-InitialEngineMode
Set-EngineMode $initMode
if ($initMode -eq "Wslc") {
    if ($rbModeWslc) { $rbModeWslc.IsChecked = $true }
    if ($rbModeVenv) { $rbModeVenv.IsChecked = $false }
} else {
    if ($rbModeVenv) { $rbModeVenv.IsChecked = $true }
    if ($rbModeWslc) { $rbModeWslc.IsChecked = $false }
}

# 2. 推論デバイスの検出 & 復元
Update-GpuDeviceBadge
$initDevMode = Get-SavedDeviceMode
if ($initDevMode -eq "Gpu" -and $script:HasNvidiaGpu) {
    if ($rbDeviceGpu) { $rbDeviceGpu.IsChecked = $true }
    if ($rbDeviceNpu) { $rbDeviceNpu.IsChecked = $false }
    if ($rbDeviceCpu) { $rbDeviceCpu.IsChecked = $false }
    Set-DeviceMode "Gpu"
} elseif ($initDevMode -eq "Npu" -and $script:HasNpu) {
    if ($rbDeviceNpu) { $rbDeviceNpu.IsChecked = $true }
    if ($rbDeviceCpu) { $rbDeviceCpu.IsChecked = $false }
    if ($rbDeviceGpu) { $rbDeviceGpu.IsChecked = $false }
    Set-DeviceMode "Npu"
} else {
    if ($rbDeviceCpu) { $rbDeviceCpu.IsChecked = $true }
    if ($rbDeviceNpu) { $rbDeviceNpu.IsChecked = $false }
    if ($rbDeviceGpu) { $rbDeviceGpu.IsChecked = $false }
    Set-DeviceMode "Cpu"
}

$script:IsInitializing = $false
$script:NeedModelRepairOnStartup = $false
if (Test-ModelsReady) {
    Protect-ModelFiles
    Write-AppLog "✔ Core AI モデル実体を確認しました (完全ポータブル保持)" "INFO"
} else {
    Write-AppLog "⚠ Core AI モデルが未配置です。ウィンドウ描画完了後に自動修復を開始します..." "WARN"
    $script:NeedModelRepairOnStartup = $true
}

Write-AppLog "=========================================="
Write-AppLog "hayamimi ランチャー $version を起動しました ($($runtimeBadge.Text))."
Write-AppLog "現在の実行基盤モード: $script:CurrentEngineMode"
Write-AppLog "現在の推論設定モード: $script:CurrentDeviceMode (既定: CPU)"
Write-AppLog "ランチャーログ: $LogFile"
Write-AppLog "Pythonログ:     $script:PythonLogFile"
Write-AppLog "コンテナログ:   $ContainerLogFile"

if ($script:CurrentEngineMode -eq "Venv") {
    if (Test-CloudSyncPath $ProjectRoot) {
        Write-AppLog "⚠ OneDrive 等のクラウド同期フォルダ配下で実行されています。仮想環境 (.venv) のファイル欠損や同期ロックを防ぐため、不調時は C:\hayamimi や %LOCALAPPDATA%\hayamimi への配置を推奨します。" "WARN"
        Protect-VenvFiles -IncludeGpu
    }
    $parentCheckDir = Split-Path -Parent $ProjectRoot
    if ($parentCheckDir -and (Split-Path -Parent $parentCheckDir)) {
        $hasLeftoverScripts = Test-Path (Join-Path $parentCheckDir "scripts\download_models.py")
        $hasLeftoverVenv = Test-Path (Join-Path $parentCheckDir ".venv\Scripts\python.exe")
        $hasLeftoverModels = Test-Path (Join-Path $parentCheckDir "models\silero_vad.onnx")
        if ($hasLeftoverScripts -or $hasLeftoverVenv -or $hasLeftoverModels) {
            Write-AppLog "⚠ 親フォルダ ($parentCheckDir) に旧版アップデートの誤配置等による残骸 (.venv / models / scripts) を検出しました。現在の動作フォルダは '$ProjectRoot' です。不要であれば整理してください。" "WARN"
        }
    }
    $venvPython = Join-Path $ProjectRoot ".venv\Scripts\python.exe"
    if (Test-Path $venvPython) {
        Write-AppLog "✔ Python 仮想環境 (.venv) 検出: 準備完了"
    } else {
        Write-AppLog "【案内】Python 仮想環境 (.venv) が未構築です。「📥 Python環境を自動構築」または起動ボタンを押してください。" "WARN"
    }
} else {
    Write-AppLog "WSL Containers (WSL3) および仮想化環境を確認中..."
    $isEnvReady = Update-EngineBannerState
    if ($isEnvReady) {
        Write-AppLog "✔ WSL Containers 検出: $script:WslcCmd"
        Write-AppLog "✔ Hypervisor 仮想化基盤: 正常稼働中"
    } else {
        $diag = Get-VirtualizationDiagnostic
        if (-not $diag.IsReady) {
            if ($diag.Reason -eq "BiosDisabled") {
                Write-AppLog "【警告】CPU ハードウェア仮想化 ($($diag.CpuVendor): VT-x / AMD-V) が BIOS で無効です。" "WARN"
            } elseif ($diag.Reason -eq "HcsServiceUnavailable") {
                Write-AppLog "【警告】仮想化基盤サービス (HCS) が未準備です (エラー: HCS_E_SERVICE_NOT_AVAILABLE)。" "WARN"
            } else {
                Write-AppLog "【警告】Windows 仮想化機能 (VirtualMachinePlatform) が無効、または再起動待ちです。" "WARN"
            }
        } elseif (-not $script:WslcCmd) {
            Write-AppLog "【警告】WSL 3.0 / WSL Containers (wslc.exe) が検出されませんでした。" "WARN"
        }
    }
}

# 稼働中の既存プロセス検出
if (Test-AppRunning) {
    Write-AppLog "既存の hayamimi ($script:CurrentEngineMode) が稼働中です。"
    Set-UIState "稼働中 (8833 / 8766)" $brushGreen $false $true
} else {
    Set-UIState "停止中" $brushGray $true $false
}

# 画面描画完了時のダイアログガイダンス (Wslc モード選択時のみ)
$window.Add_ContentRendered({
    if ($script:CurrentEngineMode -eq "Wslc") {
        $curDiag = Get-VirtualizationDiagnostic
        if (-not $curDiag.IsReady -and $curDiag.Reason -eq "BiosDisabled") {
            Show-BiosVirtualizationGuide -Diag $curDiag
        } elseif (-not $script:WslcCmd -or -not $curDiag.IsReady) {
            $ask = Show-AppConfirm -Message "hayamimi の実行に必要な仮想化機能または WSL 3.0 がセットアップされていません。`r`n`r`n※ Python venv モードを選択すれば、仮想化の設定なしで今すぐ動かせます。`r`n`r`nWSL 3.0 のセットアップを開始しますか？`r`n(管理者権限のインストール画面が開きます)" -Title "環境セットアップ - hayamimi"
            if ($ask -eq [System.Windows.MessageBoxResult]::Yes) {
                Invoke-InstallWslContainers | Out-Null
                Update-EngineBannerState | Out-Null
            }
        }
    }
})

# 起動時アップデート自動確認タイマー (起動1.2秒後に非同期で安全に実行)
# --- SAC (Smart App Control) 判定 & デスクトップショートカット自動最適化 ---
function Optimize-DesktopShortcut {
    try {
        $desktopPath = [System.Environment]::GetFolderPath("Desktop")
        $shortcutPath = Join-Path $desktopPath "hayamimi (早耳).lnk"
        if (-not (Test-Path $shortcutPath)) { return }

        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($shortcutPath)
        $curTarget = $sc.TargetPath
        $targetBat = Join-Path $ProjectRoot "start.bat"
        $targetVbs = Join-Path $ProjectRoot "start.vbs"

        # SAC 判定 (1: Enforced, 2: Evaluation)
        $isSac = Test-IsSmartAppControlActive

        if ($isSac) {
            # SAC ON なのに start.vbs を指している場合 -> start.bat に自動修復 (SACブロック回避)
            if ($curTarget -like "*start.vbs*") {
                $sc.TargetPath = $targetBat
                $sc.WindowStyle = 7
                $sc.WorkingDirectory = $ProjectRoot
                $sc.Save()
                Write-AppLog "Smart App Control (SAC) 有効環境を検出: デスクトップショートカットを start.bat に自動最適化しました。" "INFO"
            }
        } else {
            # SAC OFF 環境: start.vbs が無いか旧版 (scriptblock 残存 / MSIX pwsh 非対応) なら最新の PS7 専用版へ自動更新
            $needWriteVbs = -not (Test-Path $targetVbs)
            if (-not $needWriteVbs) {
                try {
                    $existingVbs = Get-Content -LiteralPath $targetVbs -Raw -ErrorAction SilentlyContinue
                    if ($existingVbs -match "scriptblock" -or $existingVbs -notmatch "WindowsApps\\pwsh\.exe") {
                        $needWriteVbs = $true
                    }
                } catch {}
            }
            if ($needWriteVbs) {
                $vbsCode = @"
Set WshShell = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
WshShell.CurrentDirectory = scriptDir

psCmd = ""
localAppData = WshShell.ExpandEnvironmentStrings("%LOCALAPPDATA%")
If fso.FileExists("C:\Program Files\PowerShell\7\pwsh.exe") Then
    psCmd = """C:\Program Files\PowerShell\7\pwsh.exe"""
ElseIf fso.FileExists(localAppData & "\Microsoft\WindowsApps\pwsh.exe") Then
    psCmd = """" & localAppData & "\Microsoft\WindowsApps\pwsh.exe"""
ElseIf fso.FileExists("C:\Program Files (x86)\PowerShell\7\pwsh.exe") Then
    psCmd = """C:\Program Files (x86)\PowerShell\7\pwsh.exe"""
Else
    Dim pathEnv, paths, p
    pathEnv = WshShell.ExpandEnvironmentStrings("%PATH%")
    paths = Split(pathEnv, ";")
    For Each p In paths
        If p <> "" And fso.FolderExists(p) Then
            If fso.FileExists(fso.BuildPath(p, "pwsh.exe")) Then
                psCmd = """" & fso.BuildPath(p, "pwsh.exe") & """"
                Exit For
            End If
        End If
    Next
End If

If psCmd = "" Then
    WshShell.Run """" & scriptDir & "\start.bat""", 7, False
    WScript.Quit 0
End If

targetScript = scriptDir & "\scripts\launcher_gui.ps1"
If Not fso.FileExists(targetScript) Then
    MsgBox "Cannot find launcher script:" & vbCrLf & targetScript, 16, "hayamimi launcher error"
    WScript.Quit 1
End If

cmdLine = psCmd & " -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & targetScript & """"

On Error Resume Next
WshShell.Run cmdLine, 0, False
If Err.Number <> 0 Then
    MsgBox "Failed to launch hayamimi (Error " & Err.Number & "):" & vbCrLf & _
           Err.Description & vbCrLf & vbCrLf & _
           "Command: " & cmdLine, 16, "hayamimi launcher error"
    WScript.Quit Err.Number
End If
"@
                [System.IO.File]::WriteAllText($targetVbs, $vbsCode, [System.Text.Encoding]::ASCII)
            }
        }
    } catch {}
}
Optimize-DesktopShortcut

$updateCheckTimer = [System.Windows.Threading.DispatcherTimer]::new()
$updateCheckTimer.Interval = [TimeSpan]::FromMilliseconds(1200)
$updateCheckTimer.Add_Tick({
    $updateCheckTimer.Stop()
    try {
        Update-GitOriginIfNeeded
        Write-EnvDiagnostics
        Test-AppUpdate -PromptUser -AutoCheck
    } catch {
        Write-AppLog "起動時アップデート確認中に例外が発生しました: $_" "WARN"
    }
})
$updateCheckTimer.Start()

# 起動時メンテナンス統合タイマー (Unblock -> モデル自己修復 -> 依存パッケージチェックを直列実行し競合を防止)
# ※ PowerShell では ThreadPool.QueueUserWorkItem に ScriptBlock を渡すと Runspace 不在例外で
#    プロセス全体が即死するため、必ず WPF DispatcherTimer でプロセス完了を監視する。
$script:ProcDepInstall = $null
$depInstallWatchTimer = [System.Windows.Threading.DispatcherTimer]::new()
$depInstallWatchTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$depInstallWatchTimer.Add_Tick({
    try {
        if (-not $script:ProcDepInstall) {
            $depInstallWatchTimer.Stop()
            return
        }
        if ($script:ProcDepInstall.HasExited) {
            $depInstallWatchTimer.Stop()
            $exitCode = $script:ProcDepInstall.ExitCode
            $script:ProcDepInstall = $null
            if ($exitCode -eq 0) {
                Unblock-ProjectFiles -RootDir $ProjectRoot
                Protect-VenvFiles
                Write-RequirementsHashMarker
                Write-AppLog "✔ 依存パッケージ (imageio-ffmpeg / httpx 等) の自動同期が完了しました" "INFO"
            }
        }
    } catch {
        $depInstallWatchTimer.Stop()
        $script:ProcDepInstall = $null
    }
})

$startupMaintenanceTimer = [System.Windows.Threading.DispatcherTimer]::new()
$startupMaintenanceTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$startupMaintenanceTimer.Add_Tick({
    $startupMaintenanceTimer.Stop()
    try {
        # 1. Zone.Identifier (Mark of the Web) 保持ファイルのみ解除 (1回に集約)
        Unblock-ProjectFiles -RootDir $ProjectRoot

        # 2. モデル自己修復を先に直列完了させる (依存チェックとの並走・競合を完全防止)
        if ($script:NeedModelRepairOnStartup) {
            $script:NeedModelRepairOnStartup = $false
            Ensure-ModelsIntegrity | Out-Null
        }

        # 3. Venv モードかつ待機中の場合のみ依存パッケージ整合性を確認
        if ($script:CurrentEngineMode -eq "Venv" -and -not $script:IsRepairingVenv -and -not $script:ProcDepInstall) {
            $venvDir = Join-Path $ProjectRoot ".venv"
            $venvPython = Join-Path $venvDir "Scripts\python.exe"
            if ((Test-Path $venvPython) -and (-not (Test-IsSmartAppControlActive) -or (Test-IsTrustedSignedExecutable -FilePath $venvPython))) {
                # 既に requirements.txt ハッシュマーカーが一致している健全環境では毎起動の Python 子プロセス生成を省略
                $curHash = Get-RequirementsHash
                $markerPath = Join-Path $venvDir ".hayamimi_req_hash"
                $hashMatched = $false
                if ($curHash -and (Test-Path $markerPath)) {
                    try {
                        $saved = (Get-Content -LiteralPath $markerPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue).Trim()
                        if ($saved -eq $curHash) { $hashMatched = $true }
                    } catch {}
                }
                if (-not $hashMatched) {
                    $pinfoCheck = [System.Diagnostics.ProcessStartInfo]::new()
                    $pinfoCheck.FileName = $venvPython
                    $pinfoCheck.Arguments = "-B -c `"import imageio_ffmpeg, huggingface_hub, httpx`""
                    $pinfoCheck.CreateNoWindow = $true
                    $pinfoCheck.UseShellExecute = $false
                    $procCheck = [System.Diagnostics.Process]::Start($pinfoCheck)
                    $procCheck.WaitForExit(3000) | Out-Null
                    if ($procCheck.HasExited -and $procCheck.ExitCode -ne 0) {
                        $reqFile = Join-Path $ProjectRoot "requirements.txt"
                        Write-AppLog "未適用または欠損した依存パッケージ (imageio-ffmpeg / httpx 等) を検出しました。仮想環境を同期中..." "INFO"
                        $uvCmd = Get-SafeUvCommand
                        $pinfoInstall = [System.Diagnostics.ProcessStartInfo]::new()
                        if ($uvCmd) {
                            $pinfoInstall.FileName = $uvCmd
                            if (Test-Path $reqFile) {
                                $pinfoInstall.Arguments = "pip install -r `"$reqFile`" --python `"$venvPython`""
                            } else {
                                $pinfoInstall.Arguments = "pip install imageio-ffmpeg>=0.5.1 httpx huggingface_hub --python `"$venvPython`""
                            }
                        } else {
                            Ensure-PipAvailableInVenv -PythonExe $venvPython | Out-Null
                            $pinfoInstall.FileName = $venvPython
                            if (Test-Path $reqFile) {
                                $pinfoInstall.Arguments = "-B -m pip install -r `"$reqFile`""
                            } else {
                                $pinfoInstall.Arguments = "-B -m pip install imageio-ffmpeg>=0.5.1 httpx huggingface_hub"
                            }
                        }
                        $pinfoInstall.WorkingDirectory = $ProjectRoot
                        $pinfoInstall.CreateNoWindow = $true
                        $pinfoInstall.UseShellExecute = $false
                        $pinfoInstall.Environment["PYTHONDONTWRITEBYTECODE"] = "1"
                        $script:ProcDepInstall = [System.Diagnostics.Process]::Start($pinfoInstall)
                        $depInstallWatchTimer.Start()
                    }
                    # ※ ここで Write-RequirementsHashMarker を書くと、requirements.txt のバージョン更新が
                    #    Ensure-PythonVenvUpToDate でスキップされるため、完全同期完了後のみマーカーを更新する
                }
            }
        }
    } catch {
        Write-AppLog "起動時メンテナンスをスキップしました: $_" "WARN"
    }
})
$startupMaintenanceTimer.Start()

$pollTimer.Start()

# ウィンドウ表示
$window.ShowDialog() | Out-Null

$pollTimer.Stop()
$healthTimer.Stop()
if ($updateCheckTimer -and $updateCheckTimer.IsEnabled) {
    $updateCheckTimer.Stop()
}
if ($startupMaintenanceTimer -and $startupMaintenanceTimer.IsEnabled) {
    $startupMaintenanceTimer.Stop()
}
if ($depInstallWatchTimer -and $depInstallWatchTimer.IsEnabled) {
    $depInstallWatchTimer.Stop()
}
