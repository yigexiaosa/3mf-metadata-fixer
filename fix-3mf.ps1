# fix-3mf.ps1 -- 3MF 文件修复工具
# 功能：修改 Title 为文件名、删除 DesignModelId
# 用法：双击 fix-3mf.bat
param([switch]$Scan, [switch]$Watch, [switch]$Batch)

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.IO.Compression.FileSystem

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Item '.').FullName }
$CacheFile = Join-Path $ScriptDir '.processed.json'
$LogFile   = Join-Path $ScriptDir 'fix-3mf.log'
$CutoffDate = Get-Date '2026-06-27'

# ============================================================
# 日志
# ============================================================
function Write-Log($msg) {
    try { Add-Content $LogFile ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8 } catch {}
}

# ============================================================
# 缓存
# ============================================================
function Get-ProcessedCache {
    if (-not (Test-Path $CacheFile)) { return @{} }
    try {
        $raw = Get-Content $CacheFile -Raw -Encoding UTF8
        if (-not $raw) { return @{} }
        $obj = ConvertFrom-Json $raw
        if (-not $obj) { return @{} }
        $ht = @{}
        foreach ($prop in $obj.PSObject.Properties) {
            $ht[$prop.Name] = @{
                lastModified = $prop.Value.lastModified
                processedAt  = $prop.Value.processedAt
                titleXmlEscaped = $prop.Value.titleXmlEscaped
            }
        }
        return $ht
    } catch { return @{} }
}
function Set-ProcessedCache($cache) {
    $json = ConvertTo-Json $cache -Depth 3 -Compress
    Set-Content $CacheFile $json -Encoding UTF8 -Force
}

# ============================================================
# 单文件处理
# ============================================================
function Process-OneFile($filePath) {
    $item = Get-Item -LiteralPath $filePath -ErrorAction SilentlyContinue
    if (-not $item) { return @{S='skip_err';F=Split-Path $filePath -Leaf;M='不存在'} }
    if ($item.LastWriteTime -le $CutoffDate) { return @{S='skip_old';F=Split-Path $filePath -Leaf} }

    $fileName = [System.IO.Path]::GetFileNameWithoutExtension($filePath)
    $cache = Get-ProcessedCache
    $key = $filePath.Replace('\','/')
    # 含 & 的文件需要复查旧版缓存，避免跳过已写入未转义标题的文件。
    if ($key -in $cache.Keys -and ($fileName -notlike '*&*' -or $cache[$key].titleXmlEscaped)) {
        try { if ((Get-Date $cache[$key].lastModified) -ge $item.LastWriteTime) { return @{S='skip_cached';F=Split-Path $filePath -Leaf} } } catch {}
    }

    $escapedTitle = [System.Security.SecurityElement]::Escape($fileName)
    $titlePattern = '<metadata name="Title">([^<]*)</metadata>'
    $needChange = $false
    $modelContent = $null

    # 第一步：只读检查 3dmodel.model，判断是否真的需要修改（不重建 ZIP，速度快）
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($filePath)
        $modelEntry = $zip.GetEntry('3D/3dmodel.model')
        if (-not $modelEntry) {
            $zip.Dispose()
            return @{S='skip_err';F=Split-Path $filePath -Leaf;M='无 3D/3dmodel.model'}
        }
        $s = $modelEntry.Open(); $r = New-Object System.IO.StreamReader($s, [System.Text.Encoding]::UTF8, $true)
        $modelContent = $r.ReadToEnd(); $r.Close(); $s.Close(); $zip.Dispose()

        if (-not $modelContent) {
            return @{S='skip_err';F=Split-Path $filePath -Leaf;M='3dmodel.model 为空'}
        }
        $m = [regex]::Match($modelContent, $titlePattern)
        $titleNeedsChange = $m.Success -and $m.Groups[1].Value -cne $escapedTitle
        if ($titleNeedsChange) { $needChange = $true }
        if ($modelContent -match '\s*<metadata name="DesignModelId">') { $needChange = $true }
    } catch {
        return @{S='error';F=Split-Path $filePath -Leaf;M=$_.Exception.Message}
    }

    # 无需修改：直接记缓存，跳过重建
    if (-not $needChange) {
        $cache = Get-ProcessedCache
        $cache[$key] = @{lastModified=$item.LastWriteTime.ToString('o');processedAt=(Get-Date).ToString('o');titleXmlEscaped=$true}
        Set-ProcessedCache $cache
        return @{S='skip_ok';F=Split-Path $filePath -Leaf}
    }

    # 第二步：需要修改，才做完整 ZIP 重建
    $tmpPath=''; $orig=$null; $newArchive=$null
    try {
        $orig = [System.IO.Compression.ZipFile]::OpenRead($filePath)
        $tmpPath = Join-Path ([System.IO.Path]::GetTempPath()) ('fix3_'+[System.IO.Path]::GetRandomFileName()+'.3mf')
        $fs = [System.IO.File]::Open($tmpPath, [System.IO.FileMode]::Create)
        $newArchive = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create)

        foreach ($entry in $orig.Entries) {
            if (-not $entry) { continue }
            $en = $entry.FullName.Replace('\','/')
            $ne = $newArchive.CreateEntry($en)

            if ($en -eq '3D/3dmodel.model') {
                $c = $modelContent
                if ($titleNeedsChange) {
                    $titleMetadata = '<metadata name="Title">{0}</metadata>' -f $escapedTitle
                    $c = [regex]::Replace($c, $titlePattern, [System.Text.RegularExpressions.MatchEvaluator]{ $titleMetadata })
                }
                if ($c -match '\s*<metadata name="DesignModelId">') {
                    $c = $c -replace '\s*<metadata name="DesignModelId">.*?</metadata>\r?\n?', ''
                }
                $b = [System.Text.Encoding]::UTF8.GetBytes($c)
                $ns = $ne.Open(); $ns.Write($b,0,$b.Length); $ns.Close()
            } else {
                $sin=$entry.Open(); $sout=$ne.Open(); $sin.CopyTo($sout); $sout.Close(); $sin.Close()
            }
        }
    } catch {
        if ($orig) { try{$orig.Dispose()}catch{} }; if ($newArchive) { try{$newArchive.Dispose()}catch{} }
        if ($tmpPath -and (Test-Path $tmpPath)) { Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue }
        return @{S='error';F=Split-Path $filePath -Leaf;M=$_.Exception.Message}
    }

    $orig.Dispose(); $newArchive.Dispose()

    try { Copy-Item -LiteralPath $tmpPath -Destination $filePath -Force }
    catch { return @{S='error';F=Split-Path $filePath -Leaf;M='写入失败: '+$_.Exception.Message} }
    finally { if (Test-Path $tmpPath) { Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue } }

    $cache = Get-ProcessedCache
    $cache[$key] = @{lastModified=(Get-Item -LiteralPath $filePath).LastWriteTime.ToString('o');processedAt=(Get-Date).ToString('o');titleXmlEscaped=$true}
    Set-ProcessedCache $cache

    return @{S='done';F=Split-Path $filePath -Leaf}
}

# ============================================================
# 扫描
# ============================================================
function Invoke-Scan {
    $results = @()
    $files = Get-ChildItem -LiteralPath $ScriptDir -Filter '*.3mf' -File -ErrorAction SilentlyContinue | Where-Object {$_.Name -notmatch '\.bak\.3mf$'}
    foreach ($f in $files) { $results += Process-OneFile $f.FullName }
    return $results
}

# ============================================================
# 图标
# ============================================================
function New-TrayIcon {
    try {
        $bmp=New-Object System.Drawing.Bitmap(16,16); $g=[System.Drawing.Graphics]::FromImage($bmp)
        $g.FillRectangle([System.Drawing.Brushes]::DodgerBlue,0,0,16,16)
        $f=New-Object System.Drawing.Font('Microsoft YaHei',7,[System.Drawing.FontStyle]::Bold)
        $g.DrawString('3M',$f,[System.Drawing.Brushes]::White,0,1); $g.Dispose(); $f.Dispose()
        return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    } catch { return [System.Drawing.SystemIcons]::Application }
}

# ============================================================
# 结果弹窗
# ============================================================
function Show-Result($results) {
    if (-not $results -or $results.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('无 .3mf 文件。','扫描完成','OK','Information'); return
    }
    $d=0;$so=0;$sc=0;$sk=0;$er=0;$ems=@()
    foreach($r in $results){switch($r.S){'done'{$d++}'skip_old'{$so++}'skip_cached'{$sc++}'skip_ok'{$sk++}'error'{$er++;$ems+="$($r.F):$($r.M)"}}}
    $ts=$so+$sc+$sk; $l=@()
    if($d){$l+="已修复: $d"}
    if($so){$l+="跳过旧文件: $so"}
    if($sc){$l+="跳过已处理: $sc"}
    if($ts -and !$d){$l+='全部已处理完毕'}
    if($er){$l+="失败: $er";$l+='';$l+='---错误---';$l+=$ems}
    [System.Windows.Forms.MessageBox]::Show(($l -join "`n"),'扫描完成','OK',$(if($er){'Error'}else{'Information'}))
}

# ============================================================
# 后台监控
# ============================================================
function Start-WatchMode {
    Write-Log '== 后台监控启动 =='
    $global:WatchRunning = $true
    $global:WatchPending = @{}

    # 隐藏窗体（消息循环宿主）
    $global:WatchForm = New-Object System.Windows.Forms.Form
    $global:WatchForm.WindowState = 'Minimized'
    $global:WatchForm.ShowInTaskbar = $false
    $global:WatchForm.Width = 200; $global:WatchForm.Height = 100

    # 托盘图标（最先创建，立即显示）
    $global:Tray = New-Object System.Windows.Forms.NotifyIcon
    $global:Tray.Icon = New-TrayIcon
    $global:Tray.Text = '3MF 修复 - 监控中'
    $global:Tray.Visible = $true

    $trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
    $ei = New-Object System.Windows.Forms.ToolStripMenuItem('退出')
    $ei.Add_Click({ $global:WatchRunning=$false; $global:Tray.Visible=$false; $global:Tray.Dispose(); $global:WatchForm.Close() })
    $trayMenu.Items.Add($ei) | Out-Null
    $global:Tray.ContextMenuStrip = $trayMenu

    # 初始扫描（在图标显示之后）
    $dc = 0; $er = 0
    try {
        $rs = Invoke-Scan
        $dc = ($rs | Where-Object {$_.S -eq 'done'} | Measure-Object).Count
        $er = ($rs | Where-Object {$_.S -eq 'error'} | Measure-Object).Count
        Write-Log "初始扫描完成: 修复=$dc 失败=$er"
    } catch { Write-Log "初始扫描异常: $($_.Exception.Message)" }

    # 气泡提示
    try {
        if ($dc -gt 0) {
            $global:Tray.BalloonTipTitle='初始扫描完成'
            $global:Tray.BalloonTipText="已修复 $dc 个文件"
        } else {
            $global:Tray.BalloonTipTitle='监控已启动'
            $global:Tray.BalloonTipText='已开始监控文件夹，新增/修改的 3MF 将自动处理'
        }
        $global:Tray.BalloonTipIcon='Info'
        $global:Tray.ShowBalloonTip(3000)
    } catch { Write-Log "气泡提示失败: $($_.Exception.Message)" }

    # FileSystemWatcher
    $global:FSWatcher = New-Object System.IO.FileSystemWatcher
    $global:FSWatcher.Path = $ScriptDir
    $global:FSWatcher.Filter = '*.3mf'
    $global:FSWatcher.IncludeSubdirectories = $false
    $global:FSWatcher.SynchronizingObject = $global:WatchForm
    $global:FSWatcher.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor [System.IO.NotifyFilters]::LastWrite

    $handleEvent = {
        $p = $_.FullPath
        if ($p -match '\.bak\.3mf$') { return }
        if ($global:WatchRunning) { $global:WatchPending[$p] = Get-Date }
    }
    $global:FSWatcher.add_Created($handleEvent)
    $global:FSWatcher.add_Changed($handleEvent)
    $global:FSWatcher.add_Renamed($handleEvent)
    $global:FSWatcher.EnableRaisingEvents = $true

    # 防抖定时器
    $global:DebounceTimer = New-Object System.Windows.Forms.Timer
    $global:DebounceTimer.Interval = 3000
    $global:DebounceTimer.Add_Tick({
        try {
            if (-not $global:WatchRunning) { $global:DebounceTimer.Stop(); return }
            $now = Get-Date; $tp = @()
            $keys = @($global:WatchPending.Keys)
            foreach ($k in $keys) {
                if (($now - $global:WatchPending[$k]).TotalSeconds -ge 3) { $tp += $k; $global:WatchPending.Remove($k) }
            }
            foreach ($p in $tp) {
                Start-Sleep -Milliseconds 300
                $r = Process-OneFile $p
                $fn = Split-Path $p -Leaf
                if ($r.S -eq 'done') {
                    Write-Log "已修复: $fn"
                    $global:Tray.BalloonTipTitle='已修复'; $global:Tray.BalloonTipText=$fn; $global:Tray.BalloonTipIcon='Info'; $global:Tray.ShowBalloonTip(2000)
                } elseif ($r.S -eq 'error') {
                    Write-Log "失败: $fn $($r.M)"
                    $global:Tray.BalloonTipTitle='失败'; $global:Tray.BalloonTipText="$fn $($r.M)"; $global:Tray.BalloonTipIcon='Error'; $global:Tray.ShowBalloonTip(3000)
                }
            }
        } catch { Write-Log "定时器异常: $($_.Exception.Message)" }
    })
    $global:DebounceTimer.Start()

    $global:WatchForm.Add_FormClosing({
        $global:WatchRunning = $false
        $global:FSWatcher.EnableRaisingEvents = $false
        $global:DebounceTimer.Stop(); $global:DebounceTimer.Dispose()
        $global:FSWatcher.Dispose()
        if ($global:Tray) { $global:Tray.Visible=$false; $global:Tray.Dispose() }
        Write-Log '== 监控已退出 =='
    })

    Write-Log '进入消息循环'
    [System.Windows.Forms.Application]::Run($global:WatchForm)
    Write-Log '消息循环结束'
}

# ============================================================
# 单实例检查
# ============================================================
$mutexName = 'Global\Fix3mfTool'
$createdNew = $false
$mutex = $null
try {
    $mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$createdNew)
} catch { }

# ============================================================
# 入口
# ============================================================
try {
    if ($Batch) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        Write-Host '开始扫描...'
        $r = Invoke-Scan
        $sw.Stop()
        $d=0;$so=0;$sc=0;$sk=0;$er=0
        foreach($x in $r){switch($x.S){'done'{$d++}'skip_old'{$so++}'skip_cached'{$sc++}'skip_ok'{$sk++}'error'{$er++}}}
        $summary = "耗时 $($sw.Elapsed.TotalSeconds.ToString('0.0'))s | 修复=$d 跳过旧=$so 跳过缓存=$sc 无需改=$sk 失败=$er"
        Write-Host $summary
        Write-Log "BATCH $summary"
        foreach($x in $r | Where-Object {$_.S -eq 'error'}){ Write-Host "错误: $($x.F) $($x.M)"; Write-Log "BATCH错误: $($x.F) $($x.M)" }
        exit 0
    }
    elseif ($Scan) {
        if (-not $createdNew) {
            [System.Windows.Forms.MessageBox]::Show('程序已在运行（后台监控中）。', '提示', 'OK', 'Information')
        } else {
            $r=Invoke-Scan; Show-Result $r
        }
    } elseif ($Watch) {
        Start-WatchMode
    } else {
        if (-not $createdNew) {
            [System.Windows.Forms.MessageBox]::Show('程序已在运行（后台监控中）。如需退出请右键托盘图标。', '提示', 'OK', 'Information')
        } else {
            $choice = [System.Windows.Forms.MessageBox]::Show(
                "监控文件夹: $ScriptDir`n`n是 = 后台监控（托盘）`n否 = 手动扫描`n取消 = 退出",
                '3MF 文件修复工具', 'YesNoCancel', 'Question')
            if ($choice -eq 'Yes') { Start-WatchMode }
            elseif ($choice -eq 'No') { $r=Invoke-Scan; Show-Result $r }
        }
    }
} catch {
    Write-Log "入口异常: $($_.Exception.Message)"
    [System.Windows.Forms.MessageBox]::Show("错误: $($_.Exception.Message)",'失败','OK','Error')
} finally {
    try { if ($mutex) { $mutex.ReleaseMutex(); $mutex.Dispose() } } catch {}
}
