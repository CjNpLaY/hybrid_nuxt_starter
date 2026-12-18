# --- Step 1: Ensure adb is available ---
# 优先使用全局 adb；否则使用当前目录下的 platform-tools\adb.exe；
# 如果当前目录也没有，就从镜像下载 platform-tools 并解压。
$script:AdbCommand = $null

if (Get-Command "adb" -ErrorAction SilentlyContinue) {
    $script:AdbCommand = "adb"
    Write-Host "[信息] 检测到全局 adb 命令，将直接使用。" -ForegroundColor Cyan
} else {
    Write-Host "[信息] 全局未找到 adb 命令。" -ForegroundColor Yellow

    $currentDir = (Get-Location).Path
    $platformToolsDir = Join-Path $currentDir "platform-tools"
    $adbExeLocal = Join-Path $platformToolsDir "adb.exe"

    if (-not (Test-Path $adbExeLocal)) {
        $platformToolsDirExists = Test-Path $platformToolsDir
        if ($platformToolsDirExists) {
            Write-Host "[信息] 检测到当前目录已存在 platform-tools 目录，但缺少 adb.exe，将重新下载补全。" -ForegroundColor Yellow
        } else {
            Write-Host "[信息] 当前目录未找到 platform-tools，准备从镜像下载..." -ForegroundColor Cyan
        }
        $downloadUrl = "https://googledownloads.cn/android/repository/platform-tools-latest-windows.zip"
        $zipPath = Join-Path $currentDir "platform-tools-latest-windows.zip"

        try {
            Write-Host "[下载中] $downloadUrl" -ForegroundColor Yellow
            Invoke-WebRequest -Uri $downloadUrl -OutFile $zipPath -UseBasicParsing
            Write-Host "[成功] 下载完成，正在解压..." -ForegroundColor Green
            Expand-Archive -Path $zipPath -DestinationPath $currentDir -Force
            Remove-Item $zipPath -Force
            Write-Host "[成功] platform-tools 已解压到当前目录。" -ForegroundColor Green
        } catch {
            Write-Host "[错误] 下载或解压失败: $_" -ForegroundColor Red
            exit 1
        }
    }

    if (Test-Path $adbExeLocal) {
        $script:AdbCommand = $adbExeLocal

        # Add to current session PATH
        $env:Path = "$platformToolsDir;$env:Path"

        # Add permanently to user environment variable PATH
        try {
            $currentPath = [Environment]::GetEnvironmentVariable("Path", "User")
            if ($currentPath -notlike "*$platformToolsDir*") {
                $newPath = "$platformToolsDir;$currentPath"
                [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
                Write-Host "[成功] '$platformToolsDir' 已永久添加到您的用户 PATH。" -ForegroundColor Green
            } else {
                Write-Host "[信息] '$platformToolsDir' 已存在于您的用户 PATH 中。" -ForegroundColor Gray
            }
        } catch {
            Write-Host "[错误] 更新永久 PATH 失败： $_" -ForegroundColor Red
            Write-Host "[信息] 该路径仅对当前会话有效。"  -ForegroundColor Yellow
        }
    } else {
        Write-Host "[错误] 未找到 adb.exe，也无法下载 platform-tools，脚本退出。" -ForegroundColor Red
        exit 1
    }
}

# 要映射的端口列表
$ports = @(3000)

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "  adb 连接工具  " -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

while ($true) {
    Write-Host "[正在检查 adb 服务状态...]" -ForegroundColor DarkGray
    $serverOutput = & $script:AdbCommand start-server 2>&1
    $justStarted = $serverOutput -match "daemon not running|daemon started"
    if ($justStarted) {
        Write-Host "[adb 服务正在启动，稍等...]" -ForegroundColor DarkGray
        Start-Sleep -Seconds 3
    } else {
        Write-Host "[adb 服务已运行]" -ForegroundColor DarkGray
    }

    Write-Host "`n[正在检查设备状态...]" -ForegroundColor Cyan

    # 获取设备列表
    $devicesOutput = & $script:AdbCommand devices 2>&1
    $lines = $devicesOutput -split "`r`n|`n"
    
    # 筛选出状态为 "device" 的设备
    $connectedDevices = @()
    foreach ($line in $lines) {
        if ($line -match "^(.*?)\s+device$") {
            $deviceId = $matches[1]
            $connectedDevices += $deviceId
        }
    }
    
    if ($connectedDevices.Count -gt 0) {
        Write-Host "[发现设备当前已连接的设备]" -ForegroundColor Green
        foreach ($dev in $connectedDevices) {
            Write-Host "  → $dev" -ForegroundColor Yellow
        }
        
        Write-Host "[正在设置 reverse 映射...]" -ForegroundColor Green
        foreach ($port in $ports) {
            $result = & $script:AdbCommand reverse "tcp:$port" "tcp:$port" 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "  ✓ tcp:$port → localhost:$port" -ForegroundColor Yellow
            } else {
                Write-Host "  ✗ tcp:$port 失败: $result" -ForegroundColor Red
            }
        }
        
        Write-Host "当前 reverse 列表：" -ForegroundColor Cyan
        & $script:AdbCommand reverse --list

        # --- Post-connect menu ---
        $menuChoice = ""
        while ($menuChoice -notin @("1","2","3")) {
            Write-Host "`n连接成功，请选择要执行的操作：" -ForegroundColor Cyan
            Write-Host "  1. 安装 apk 到手机"
            Write-Host "  2. 关闭窗口"
            Write-Host "  3. 继续监听连接状态"
            $menuChoice = Read-Host "请输入您的选择 (1/2/3)"
            $menuChoice = $menuChoice.Trim()
            if ($menuChoice -eq "") { $menuChoice = "3" }
        }

        switch ($menuChoice) {
            "1" {
                $apkPath = Read-Host "请输入 apk 文件的路径"
                if ([string]::IsNullOrEmpty($apkPath) -or -not (Test-Path $apkPath)) {
                    Write-Host "[错误] 无效或不存在的 apk 文件。" -ForegroundColor Red
                } else {
                    Write-Host "[安装中] 如果手机未安装过该应用，请按手机提示完成安装" -ForegroundColor Yellow
                    $installResult = & $script:AdbCommand install -r $apkPath 2>&1
                    if ($LASTEXITCODE -eq 0) {
                        Write-Host "[成功] 应用已成功安装。" -ForegroundColor Green
                    } else {
                        Write-Host "[失败] $installResult" -ForegroundColor Red
                    }
                }
                # After install, ask whether to continue monitoring or exit
                $postInstallChoice = Read-Host "按键继续监听连接状态，或输入 'q' 退出脚本"
                if ($postInstallChoice.ToLower() -eq 'q') {
                    Write-Host "[Exit] 脚本已停止" -ForegroundColor Magenta
                    exit
                }
                # Otherwise fall through to monitoring loop below
            }
            "2" {
                Write-Host "[Exit] 关闭窗口"  -ForegroundColor Magenta
                exit
            }
            "3" {
                # Continue to monitoring loop
            }
        }
        
        Write-Host "[监听连接状态...可关闭]" -ForegroundColor Cyan
        
        # 监控设备是否在线
        while ($true) {
            $test = & $script:AdbCommand shell echo ok 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Host "[设备断开，返回等待状态]" -ForegroundColor Magenta
                break
            }
            Start-Sleep -Seconds 3
        }
    } else {
        Write-Host "[当前没有任何设备处于连接状态。]" -ForegroundColor Red
        
        # 询问用户操作（带 5 秒倒计时；超时则继续等待并重新倒计时）
        $choice = ""
        while ($choice -notin @("Y","N","Q")) {
            Write-Host "是否要进行无线配对？(Y=配对 / N=继续等待 / Q=退出脚本)" -ForegroundColor Cyan
            Write-Host "  (5 秒内无输入将继续等待；按任意键可立即开始输入)" -ForegroundColor Gray

            $input = $null
            Write-Host "  倒计时: 5 秒 …" -NoNewline -ForegroundColor Yellow
            for ($i = 5; $i -gt 0; $i--) {
                if ($host.UI.RawUI.KeyAvailable) {
                    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                    Write-Host ""
                    $input = Read-Host "  请输入选择"
                    break
                }
                Start-Sleep -Seconds 1
                Write-Host "`r  倒计时: $($i - 1) 秒 …   " -NoNewline -ForegroundColor Yellow
            }
            Write-Host ""

            if ($null -eq $input) {
                # 5 秒内无输入：继续等待，重新进入倒计时
                Write-Host "  [5 秒内无输入，继续等待...]" -ForegroundColor Magenta
                Start-Sleep -Seconds 1
                continue
            }

            $choice = $input.ToUpper().Trim()
        }
        
        switch ($choice) {
            "Y" {
                Write-Host "[配对模式] 请输入配对信息：" -ForegroundColor Cyan
                $pairAddress = Read-Host "  配对地址 (例如 192.168.1.100:37000)"
                $pairCode = Read-Host "  配对码 (6位数字)"
                
                Write-Host "[执行配对] adb pair $pairAddress" -ForegroundColor Yellow
                $pairResult = $pairCode | & $script:AdbCommand pair $pairAddress 2>&1
                if ($LASTEXITCODE -eq 0) {
                    Write-Host "  配对命令已执行，请在手机上确认配对码：$pairCode" -ForegroundColor Yellow
                    Write-Host "  如果配对成功，设备将出现在列表中。" -ForegroundColor Green
                } else {
                    Write-Host "  配对命令失败: $pairResult" -ForegroundColor Red
                }
                # 继续循环，重新检查设备
            }
            "N" {
                Write-Host "[继续等待] 3秒后重新检查..." -ForegroundColor Cyan
                Start-Sleep -Seconds 3
            }
            "Q" {
                Write-Host "[退出] 脚本已停止。" -ForegroundColor Magenta
                exit
            }
        }
    }
}