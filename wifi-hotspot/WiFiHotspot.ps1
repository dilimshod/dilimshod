<#
.SYNOPSIS
    WiFi Hotspot — раздача Wi-Fi с компьютера на Windows 10/11.

.DESCRIPTION
    Компьютер подключён к Wi-Fi точке (роутеру) и раздаёт этот же интернет
    через собственную точку доступа (режим «Wi-Fi -> Wi-Fi», репитер).

    Основной режим: системный «Мобильный хот-спот» Windows через WinRT API
    (Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager).
    Резервный режим: «размещённая сеть» (netsh wlan hostednetwork) + ICS —
    только для старых драйверов, которые её поддерживают.

    Запуск: двойной щелчок по Start-WiFiHotspot.bat (GUI).
    Командная строка (Windows PowerShell 5.1):
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Start -Ssid "MyNet" -Password "12345678"
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Stop
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Status
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Start -Watchdog   # держать включённым
#>
[CmdletBinding()]
param(
    [switch]$Start,
    [switch]$Stop,
    [switch]$Status,
    [switch]$Watchdog,
    [string]$Ssid,
    [string]$Password,
    [ValidateSet('Auto', '2.4', '5')]
    [string]$Band
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

# --------------------------------------------------------------------------
#  Проверка среды
# --------------------------------------------------------------------------
if ($PSVersionTable.PSEdition -ne 'Desktop') {
    Write-Host 'Нужен Windows PowerShell 5.1 (powershell.exe), а не PowerShell 7 (pwsh).' -ForegroundColor Red
    Write-Host 'Запустите Start-WiFiHotspot.bat.'
    exit 1
}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:AppName      = 'WiFi Hotspot'
$script:SettingsDir  = Join-Path $env:APPDATA 'WiFiHotspot'
$script:SettingsFile = Join-Path $script:SettingsDir 'settings.json'
$script:TaskName     = 'WiFiHotspotAutostart'
$script:IcsRegPath   = 'HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings'

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# --------------------------------------------------------------------------
#  WinRT: загрузка типов и ожидание асинхронных операций
# --------------------------------------------------------------------------
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]
$null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]

$script:AsTaskOp = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

$script:AsTaskAction = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncAction'
} | Select-Object -First 1

function Wait-Task([System.Threading.Tasks.Task]$Task, [int]$TimeoutSec) {
    $deadline = [DateTime]::Now.AddSeconds($TimeoutSec)
    while (-not $Task.IsCompleted) {
        if ([DateTime]::Now -gt $deadline) { throw "Операция не завершилась за $TimeoutSec с." }
        # не «замораживаем» окно GUI во время ожидания
        if ('System.Windows.Forms.Application' -as [type]) { [System.Windows.Forms.Application]::DoEvents() }
        Start-Sleep -Milliseconds 100
    }
    if ($Task.IsFaulted) { throw $Task.Exception.InnerException }
}

function Wait-WinRtOperation($Operation, [Type]$ResultType, [int]$TimeoutSec = 40) {
    $task = $script:AsTaskOp.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    Wait-Task $task $TimeoutSec
    $task.Result
}

function Wait-WinRtAction($Action, [int]$TimeoutSec = 40) {
    $task = $script:AsTaskAction.Invoke($null, @($Action))
    Wait-Task $task $TimeoutSec
}

# --------------------------------------------------------------------------
#  Тексты состояний
# --------------------------------------------------------------------------
$script:CapabilityText = @{
    'Enabled'                          = 'доступна'
    'DisabledByGroupPolicy'            = 'запрещена групповой политикой'
    'DisabledByHardwareLimitation'     = 'не поддерживается Wi-Fi адаптером/драйвером'
    'DisabledByOperator'               = 'запрещена оператором'
    'DisabledBySku'                    = 'не поддерживается этой редакцией Windows'
    'DisabledByRequiredAppNotInstalled'= 'нет требуемого приложения'
    'DisabledDueToUnknownCause'        = 'недоступна по неизвестной причине'
    'DisabledBySystemCapability'       = 'отключена системой'
}
$script:StatusText = @{
    'Success'                    = 'успешно'
    'Unknown'                    = 'неизвестная ошибка'
    'MobileBroadbandDeviceOff'   = 'модем выключен'
    'WiFiDeviceOff'              = 'Wi-Fi выключен'
    'EntitlementCheckTimeout'    = 'тайм-аут проверки оператора'
    'EntitlementCheckFailure'    = 'оператор запретил раздачу'
    'OperationInProgress'        = 'операция уже выполняется'
    'BluetoothDeviceOff'         = 'Bluetooth выключен'
    'NetworkLimitedConnectivity' = 'ограниченное подключение к сети'
}
$script:StateText = @{
    'On'           = 'ВКЛЮЧЕНА'
    'Off'          = 'выключена'
    'InTransition' = 'переключается...'
    'Unknown'      = 'неизвестно'
}

# --------------------------------------------------------------------------
#  Мобильный хот-спот (основной режим)
# --------------------------------------------------------------------------
function Get-UpstreamInfo {
    $conn = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
    if ($null -eq $conn) { return $null }
    $ssidUp = $null
    if ($conn.IsWlanConnectionProfile) {
        try { $ssidUp = $conn.WlanConnectionProfileDetails.GetConnectedSsid() } catch { }
    }
    [pscustomobject]@{
        Profile = $conn
        Name    = $conn.ProfileName
        IsWlan  = [bool]$conn.IsWlanConnectionProfile
        Ssid    = $ssidUp
    }
}

function Get-TetheringManager {
    $up = Get-UpstreamInfo
    if ($null -eq $up) {
        throw 'Компьютер не подключён к интернету. Сначала подключитесь к Wi-Fi точке (роутеру).'
    }
    $cap = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($up.Profile)
    if ("$cap" -ne 'Enabled') {
        $t = $script:CapabilityText["$cap"]; if (-not $t) { $t = "$cap" }
        throw "Раздача с подключения «$($up.Name)» недоступна: $t. Попробуйте резервный режим (netsh) или USB Wi-Fi адаптер."
    }
    [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($up.Profile)
}

function Get-HotspotStatus {
    $up = Get-UpstreamInfo
    $result = [ordered]@{
        Upstream     = if ($up) { if ($up.Ssid) { "$($up.Name) (Wi-Fi: $($up.Ssid))" } else { $up.Name } } else { 'нет подключения к интернету' }
        UpstreamWlan = if ($up) { $up.IsWlan } else { $false }
        State        = 'Unknown'
        Ssid         = ''
        Passphrase   = ''
        Band         = ''
        ClientCount  = 0
        MaxClients   = 0
        Clients      = @()
        Error        = $null
    }
    try {
        $tm  = Get-TetheringManager
        $cfg = $tm.GetCurrentAccessPointConfiguration()
        $result.State       = "$($tm.TetheringOperationalState)"
        $result.Ssid        = $cfg.Ssid
        $result.Passphrase  = $cfg.Passphrase
        try { $result.Band  = "$($cfg.Band)" } catch { }
        $result.ClientCount = $tm.ClientCount
        $result.MaxClients  = $tm.MaxClientCount
        if ($result.State -eq 'On') {
            $list = @()
            try {
                foreach ($c in $tm.GetTetheringClients()) {
                    $names = @(); foreach ($h in $c.HostNames) { $names += $h.DisplayName }
                    $list += [pscustomobject]@{ Mac = $c.MacAddress; Hosts = ($names -join ', ') }
                }
            } catch { }
            $result.Clients = $list
        }
    } catch {
        $result.Error = $_.Exception.Message
    }
    [pscustomobject]$result
}

function Set-HotspotConfig([string]$NewSsid, [string]$NewPassword, [string]$NewBand) {
    if ([string]::IsNullOrWhiteSpace($NewSsid) -or $NewSsid.Length -gt 32) {
        throw 'Имя сети (SSID) должно содержать от 1 до 32 символов.'
    }
    if ($NewPassword.Length -lt 8 -or $NewPassword.Length -gt 63) {
        throw 'Пароль должен содержать от 8 до 63 символов.'
    }
    $tm  = Get-TetheringManager
    $cfg = $tm.GetCurrentAccessPointConfiguration()
    $cfg.Ssid       = $NewSsid
    $cfg.Passphrase = $NewPassword
    if ($NewBand) {
        try {
            $bandEnum = [Windows.Networking.NetworkOperators.TetheringWiFiBand]
            $value = switch ($NewBand) { '2.4' { $bandEnum::TwoPointFourGigahertz } '5' { $bandEnum::FiveGigahertz } default { $bandEnum::Auto } }
            if ($value -eq $bandEnum::Auto -or $cfg.IsBandSupported($value)) {
                $cfg.Band = $value
            } else {
                Write-Log "Диапазон $NewBand ГГц не поддерживается адаптером — оставлен «Авто»."
                $cfg.Band = $bandEnum::Auto
            }
        } catch {
            Write-Log 'Выбор диапазона недоступен в этой версии Windows (нужна 10 версии 2004+). Пропущено.'
        }
    }
    Wait-WinRtAction ($tm.ConfigureAccessPointAsync($cfg))
}

function Start-Hotspot {
    $tm = Get-TetheringManager
    if ("$($tm.TetheringOperationalState)" -eq 'On') { Write-Log 'Раздача уже включена.'; return $true }
    $r = Wait-WinRtOperation ($tm.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -eq 'Success') { Write-Log 'Раздача включена.'; return $true }
    $t = $script:StatusText["$($r.Status)"]; if (-not $t) { $t = "$($r.Status)" }
    $extra = if ($r.AdditionalErrorMessage) { " ($($r.AdditionalErrorMessage))" } else { '' }
    throw "Не удалось включить раздачу: $t$extra"
}

function Stop-Hotspot {
    $tm = Get-TetheringManager
    if ("$($tm.TetheringOperationalState)" -eq 'Off') { Write-Log 'Раздача уже выключена.'; return }
    $r = Wait-WinRtOperation ($tm.StopTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -eq 'Success') { Write-Log 'Раздача выключена.' }
    else { throw "Не удалось выключить раздачу: $($r.Status) $($r.AdditionalErrorMessage)" }
}

# Windows сама выключает хот-спот, если к нему никто не подключён (обычно через 5 мин).
function Get-PeerlessTimeoutDisabled {
    try { (Get-ItemProperty -Path $script:IcsRegPath -Name PeerlessTimeoutEnabled -ErrorAction Stop).PeerlessTimeoutEnabled -eq 0 }
    catch { $false }
}
function Set-PeerlessTimeoutDisabled([bool]$Disabled) {
    if (-not (Test-IsAdmin)) { throw 'Нужны права администратора.' }
    if (-not (Test-Path $script:IcsRegPath)) { New-Item -Path $script:IcsRegPath -Force | Out-Null }
    $v = if ($Disabled) { 0 } else { 1 }
    New-ItemProperty -Path $script:IcsRegPath -Name PeerlessTimeoutEnabled -Value $v -PropertyType DWord -Force | Out-Null
    try { Restart-Service icssvc -Force -ErrorAction Stop } catch { }
}

# --------------------------------------------------------------------------
#  Резервный режим: netsh wlan hostednetwork + ICS
# --------------------------------------------------------------------------
function Invoke-Netsh([string]$Arguments) {
    # stderr перенаправляется внутри cmd: в PowerShell 5.1 «2>&1» у внешней
    # программы при ErrorActionPreference=Stop превращается в исключение
    $out = cmd.exe /c "chcp 65001 >nul & netsh $Arguments 2>&1" | Out-String
    $out.Trim()
}

function Set-IcsSharing([string]$PublicName, [string]$PrivateName, [bool]$Enable) {
    $mgr = New-Object -ComObject HNetCfg.HNetShare
    foreach ($c in $mgr.EnumEveryConnection) {
        $props = $mgr.NetConnectionProps.Invoke($c)
        $cfg   = $mgr.INetSharingConfigurationForINetConnection.Invoke($c)
        if ($cfg.SharingEnabled) { $cfg.DisableSharing() }
        if ($Enable) {
            if ($props.Name -eq $PublicName)  { $cfg.EnableSharing(0) }   # 0 = публичное (интернет)
            if ($props.Name -eq $PrivateName) { $cfg.EnableSharing(1) }   # 1 = частное (раздача)
        }
    }
}

function Start-LegacyHotspot([string]$NewSsid, [string]$NewPassword) {
    if (-not (Test-IsAdmin)) { throw 'Резервный режим требует прав администратора.' }
    if ($NewPassword.Length -lt 8) { throw 'Пароль должен содержать не менее 8 символов.' }
    Write-Log (Invoke-Netsh "wlan set hostednetwork mode=allow ssid=`"$NewSsid`" key=`"$NewPassword`" keyUsage=persistent")
    $out = Invoke-Netsh 'wlan start hostednetwork'
    Write-Log $out
    $virt = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -like '*Hosted Network*' } | Select-Object -First 1
    if (-not $virt) { throw 'Драйвер не поддерживает размещённую сеть (hostednetwork). Резервный режим невозможен.' }
    $pub = Get-NetConnectionProfile | Where-Object { $_.IPv4Connectivity -eq 'Internet' -and $_.InterfaceAlias -ne $virt.Name } | Select-Object -First 1
    if (-not $pub) { throw 'Не найдено подключение с доступом в интернет.' }
    Set-IcsSharing -PublicName $pub.InterfaceAlias -PrivateName $virt.Name -Enable $true
    Write-Log "ICS: «$($pub.InterfaceAlias)» -> «$($virt.Name)». Резервная раздача включена."
}

function Stop-LegacyHotspot {
    if (-not (Test-IsAdmin)) { throw 'Нужны права администратора.' }
    try { Set-IcsSharing -PublicName '' -PrivateName '' -Enable $false } catch { Write-Log "ICS: $($_.Exception.Message)" }
    Write-Log (Invoke-Netsh 'wlan stop hostednetwork')
}

function Get-Diagnostics {
    $sb = New-Object System.Text.StringBuilder
    $os = Get-CimInstance Win32_OperatingSystem
    [void]$sb.AppendLine("Windows: $($os.Caption) $($os.Version) (сборка $($os.BuildNumber))")
    [void]$sb.AppendLine("Права администратора: $(if (Test-IsAdmin) {'да'} else {'нет'})")
    $up = Get-UpstreamInfo
    if ($up) {
        [void]$sb.AppendLine("Интернет-подключение: $($up.Name); Wi-Fi: $($up.IsWlan); SSID: $($up.Ssid)")
        $cap = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($up.Profile)
        $t = $script:CapabilityText["$cap"]; if (-not $t) { $t = "$cap" }
        [void]$sb.AppendLine("Мобильный хот-спот: $t")
    } else {
        [void]$sb.AppendLine('Интернет-подключение: НЕТ')
    }
    [void]$sb.AppendLine("Служба icssvc: $((Get-Service icssvc -ErrorAction SilentlyContinue).Status)")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('=== netsh wlan show interfaces ===')
    [void]$sb.AppendLine((Invoke-Netsh 'wlan show interfaces'))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('=== netsh wlan show drivers ===')
    [void]$sb.AppendLine((Invoke-Netsh 'wlan show drivers'))
    $sb.ToString()
}

# --------------------------------------------------------------------------
#  Настройки и автозапуск
# --------------------------------------------------------------------------
function Get-Settings {
    $s = [ordered]@{ Ssid = "Hotspot-$env:COMPUTERNAME"; Password = ''; Band = 'Auto'; Watchdog = $true }
    if (Test-Path $script:SettingsFile) {
        try {
            $j = Get-Content $script:SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @('Ssid', 'Password', 'Band', 'Watchdog')) {
                if ($j.PSObject.Properties[$k]) { $s[$k] = $j.$k }
            }
        } catch { }
    }
    if ($s.Ssid.Length -gt 32) { $s.Ssid = $s.Ssid.Substring(0, 32) }
    [pscustomobject]$s
}

function Save-Settings($Settings) {
    if (-not (Test-Path $script:SettingsDir)) { New-Item -ItemType Directory -Path $script:SettingsDir -Force | Out-Null }
    $Settings | ConvertTo-Json | Set-Content -Path $script:SettingsFile -Encoding UTF8
}

function Get-AutostartEnabled {
    $null -ne (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue)
}

function Set-AutostartEnabled([bool]$Enabled) {
    if (-not (Test-IsAdmin)) { throw 'Нужны права администратора.' }
    if ($Enabled) {
        $ps  = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arg = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Start -Watchdog"
        $action    = New-ScheduledTaskAction -Execute $ps -Argument $arg
        $trigger   = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
        $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
        $set       = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
        Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $set -Force | Out-Null
    } else {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
    }
}

# --------------------------------------------------------------------------
#  Журнал (консоль или окно GUI)
# --------------------------------------------------------------------------
$script:LogBox = $null
function Write-Log([string]$Message) {
    if ([string]::IsNullOrWhiteSpace($Message)) { return }
    $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $Message
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + [Environment]::NewLine)
    } else {
        Write-Host $line
    }
}

# --------------------------------------------------------------------------
#  Режим командной строки
# --------------------------------------------------------------------------
if ($Start -or $Stop -or $Status) {
    $settings = Get-Settings
    if ($Ssid)     { $settings.Ssid = $Ssid }
    if ($Password) { $settings.Password = $Password }
    if ($Band)     { $settings.Band = $Band }
    try {
        if ($Status) {
            $st = Get-HotspotStatus
            $st | Select-Object Upstream, State, Ssid, Band, ClientCount, MaxClients, Error | Format-List
            if ($st.Clients) { $st.Clients | Format-Table -AutoSize }
        }
        if ($Stop) { Stop-Hotspot }
        if ($Start) {
            if ($Ssid -or $Password -or $Band) {
                if ($settings.Password) { Set-HotspotConfig $settings.Ssid $settings.Password $settings.Band; Save-Settings $settings }
            }
            [void](Start-Hotspot)
            if ($Watchdog) {
                Write-Log 'Сторожевой режим: проверка каждые 15 с. Ctrl+C — выход.'
                while ($true) {
                    Start-Sleep -Seconds 15
                    try {
                        $tm = Get-TetheringManager
                        if ("$($tm.TetheringOperationalState)" -eq 'Off') {
                            Write-Log 'Раздача выключилась — включаю снова...'
                            [void](Start-Hotspot)
                        }
                    } catch { Write-Log $_.Exception.Message }
                }
            }
        }
        exit 0
    } catch {
        Write-Log "ОШИБКА: $($_.Exception.Message)"
        exit 2
    }
}

# --------------------------------------------------------------------------
#  Графический интерфейс
# --------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$settings = Get-Settings
$isAdmin  = Test-IsAdmin

$form = New-Object System.Windows.Forms.Form
$form.Text = "$script:AppName — раздача Wi-Fi" + $(if ($isAdmin) { ' (администратор)' } else { '' })
$form.Size = New-Object System.Drawing.Size(640, 720)
$form.MinimumSize = $form.Size
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

function New-Label($text, $x, $y, $w = 150) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.Location = New-Object System.Drawing.Point($x, $y); $l.Size = New-Object System.Drawing.Size($w, 22)
    $form.Controls.Add($l); $l
}

# --- состояние ---
$grpState = New-Object System.Windows.Forms.GroupBox
$grpState.Text = 'Состояние'; $grpState.Location = New-Object System.Drawing.Point(12, 8); $grpState.Size = New-Object System.Drawing.Size(600, 82)
$grpState.Anchor = 'Top,Left,Right'
$form.Controls.Add($grpState)

$lblUp = New-Object System.Windows.Forms.Label
$lblUp.Location = New-Object System.Drawing.Point(12, 22); $lblUp.Size = New-Object System.Drawing.Size(575, 22)
$lblUp.Text = 'Источник интернета: ...'
$grpState.Controls.Add($lblUp)

$lblState = New-Object System.Windows.Forms.Label
$lblState.Location = New-Object System.Drawing.Point(12, 48); $lblState.Size = New-Object System.Drawing.Size(575, 24)
$lblState.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
$lblState.Text = 'Раздача: ...'
$grpState.Controls.Add($lblState)

# --- параметры сети ---
$null = New-Label 'Имя сети (SSID):' 16 104
$txtSsid = New-Object System.Windows.Forms.TextBox
$txtSsid.Location = New-Object System.Drawing.Point(170, 101); $txtSsid.Size = New-Object System.Drawing.Size(260, 24); $txtSsid.MaxLength = 32
$txtSsid.Text = $settings.Ssid
$form.Controls.Add($txtSsid)

$null = New-Label 'Пароль (8–63):' 16 136
$txtPass = New-Object System.Windows.Forms.TextBox
$txtPass.Location = New-Object System.Drawing.Point(170, 133); $txtPass.Size = New-Object System.Drawing.Size(260, 24); $txtPass.MaxLength = 63
$txtPass.UseSystemPasswordChar = $true
$txtPass.Text = $settings.Password
$form.Controls.Add($txtPass)

$chkShow = New-Object System.Windows.Forms.CheckBox
$chkShow.Text = 'показать'; $chkShow.Location = New-Object System.Drawing.Point(440, 134); $chkShow.Size = New-Object System.Drawing.Size(90, 22)
$chkShow.Add_CheckedChanged({ $txtPass.UseSystemPasswordChar = -not $chkShow.Checked })
$form.Controls.Add($chkShow)

$btnGen = New-Object System.Windows.Forms.Button
$btnGen.Text = 'Сгенерировать'; $btnGen.Location = New-Object System.Drawing.Point(440, 100); $btnGen.Size = New-Object System.Drawing.Size(120, 26)
$btnGen.Add_Click({
    $chars = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789'.ToCharArray()
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $bytes = New-Object byte[] 12; $rng.GetBytes($bytes)
    $txtPass.Text = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    $chkShow.Checked = $true
})
$form.Controls.Add($btnGen)

$null = New-Label 'Диапазон:' 16 168
$cmbBand = New-Object System.Windows.Forms.ComboBox
$cmbBand.DropDownStyle = 'DropDownList'
$cmbBand.Location = New-Object System.Drawing.Point(170, 165); $cmbBand.Size = New-Object System.Drawing.Size(260, 24)
[void]$cmbBand.Items.AddRange(@('Auto', '2.4', '5'))
$cmbBand.SelectedItem = if ($cmbBand.Items.Contains([string]$settings.Band)) { [string]$settings.Band } else { 'Auto' }
$form.Controls.Add($cmbBand)
$lblBandHint = New-Label '«Auto» — рекомендуется' 440 168 170
$lblBandHint.ForeColor = [System.Drawing.Color]::Gray

# --- кнопки ---
$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = '▶  Включить раздачу'; $btnStart.Location = New-Object System.Drawing.Point(16, 204); $btnStart.Size = New-Object System.Drawing.Size(190, 38)
$btnStart.BackColor = [System.Drawing.Color]::FromArgb(220, 245, 225)
$form.Controls.Add($btnStart)

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = '■  Выключить'; $btnStop.Location = New-Object System.Drawing.Point(214, 204); $btnStop.Size = New-Object System.Drawing.Size(150, 38)
$form.Controls.Add($btnStop)

$btnDiag = New-Object System.Windows.Forms.Button
$btnDiag.Text = 'Диагностика'; $btnDiag.Location = New-Object System.Drawing.Point(372, 204); $btnDiag.Size = New-Object System.Drawing.Size(120, 38)
$form.Controls.Add($btnDiag)

$btnSettings = New-Object System.Windows.Forms.Button
$btnSettings.Text = 'Параметры Windows'; $btnSettings.Location = New-Object System.Drawing.Point(498, 204); $btnSettings.Size = New-Object System.Drawing.Size(114, 38)
$btnSettings.Add_Click({ Start-Process 'ms-settings:network-mobilehotspot' })
$form.Controls.Add($btnSettings)

# --- опции ---
$chkWatch = New-Object System.Windows.Forms.CheckBox
$chkWatch.Text = 'Автоматически включать снова, если раздача отключилась (сторож)'
$chkWatch.Location = New-Object System.Drawing.Point(16, 252); $chkWatch.Size = New-Object System.Drawing.Size(590, 22)
$chkWatch.Checked = [bool]$settings.Watchdog
$form.Controls.Add($chkWatch)

$chkPeerless = New-Object System.Windows.Forms.CheckBox
$chkPeerless.Text = 'Не выключать раздачу, когда нет подключённых устройств'
$chkPeerless.Location = New-Object System.Drawing.Point(16, 276); $chkPeerless.Size = New-Object System.Drawing.Size(590, 22)
$chkPeerless.Checked = Get-PeerlessTimeoutDisabled
$chkPeerless.Enabled = $isAdmin
$form.Controls.Add($chkPeerless)

$chkAuto = New-Object System.Windows.Forms.CheckBox
$chkAuto.Text = 'Включать раздачу при входе в Windows (автозапуск)'
$chkAuto.Location = New-Object System.Drawing.Point(16, 300); $chkAuto.Size = New-Object System.Drawing.Size(590, 22)
$chkAuto.Checked = Get-AutostartEnabled
$chkAuto.Enabled = $isAdmin
$form.Controls.Add($chkAuto)

$btnLegacy = New-Object System.Windows.Forms.Button
$btnLegacy.Text = 'Резервный режим (netsh)…'; $btnLegacy.Location = New-Object System.Drawing.Point(16, 326); $btnLegacy.Size = New-Object System.Drawing.Size(210, 28)
$btnLegacy.Enabled = $isAdmin
$form.Controls.Add($btnLegacy)

$btnLegacyStop = New-Object System.Windows.Forms.Button
$btnLegacyStop.Text = 'Остановить резервный'; $btnLegacyStop.Location = New-Object System.Drawing.Point(232, 326); $btnLegacyStop.Size = New-Object System.Drawing.Size(180, 28)
$btnLegacyStop.Enabled = $isAdmin
$form.Controls.Add($btnLegacyStop)

# --- клиенты ---
$lblClients = New-Label 'Подключённые устройства: 0' 16 364 400
$lvClients = New-Object System.Windows.Forms.ListView
$lvClients.View = 'Details'; $lvClients.FullRowSelect = $true; $lvClients.GridLines = $true
$lvClients.Location = New-Object System.Drawing.Point(16, 388); $lvClients.Size = New-Object System.Drawing.Size(596, 110)
$lvClients.Anchor = 'Top,Left,Right'
[void]$lvClients.Columns.Add('MAC-адрес', 170)
[void]$lvClients.Columns.Add('Имя / IP', 400)
$form.Controls.Add($lvClients)

# --- журнал ---
$null = New-Label 'Журнал:' 16 506
$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Multiline = $true; $txtLog.ScrollBars = 'Vertical'; $txtLog.ReadOnly = $true
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$txtLog.Location = New-Object System.Drawing.Point(16, 530); $txtLog.Size = New-Object System.Drawing.Size(596, 136)
$txtLog.Anchor = 'Top,Bottom,Left,Right'
$form.Controls.Add($txtLog)
$script:LogBox = $txtLog

# --- логика ---
$script:WantOn    = $false
$script:Busy      = $false
$script:LastState = ''
$script:Tick      = 0

function Update-Status {
    $st = Get-HotspotStatus
    $lblUp.Text = "Источник интернета: $($st.Upstream)"
    if ($st.Error) {
        $lblState.Text = 'Раздача: недоступна'
        $lblState.ForeColor = [System.Drawing.Color]::Firebrick
        if ($script:LastState -ne "ERR:$($st.Error)") { Write-Log $st.Error }
        $script:LastState = "ERR:$($st.Error)"
    } else {
        $t = $script:StateText[$st.State]; if (-not $t) { $t = $st.State }
        $lblState.Text = "Раздача: $t" + $(if ($st.State -eq 'On') { "   «$($st.Ssid)»" } else { '' })
        $lblState.ForeColor = if ($st.State -eq 'On') { [System.Drawing.Color]::ForestGreen } else { [System.Drawing.Color]::DimGray }
        if ($script:LastState -and $script:LastState -ne $st.State) { Write-Log "Состояние: $t" }
        $script:LastState = $st.State
    }
    $lblClients.Text = "Подключённые устройства: $($st.ClientCount)" + $(if ($st.MaxClients) { " из $($st.MaxClients)" } else { '' })
    $lvClients.BeginUpdate(); $lvClients.Items.Clear()
    foreach ($c in $st.Clients) {
        $item = New-Object System.Windows.Forms.ListViewItem($c.Mac)
        [void]$item.SubItems.Add($c.Hosts)
        [void]$lvClients.Items.Add($item)
    }
    $lvClients.EndUpdate()
    $st
}

function Invoke-Safe([scriptblock]$Block) {
    if ($script:Busy) { return }
    $script:Busy = $true
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try { & $Block }
    catch {
        Write-Log "ОШИБКА: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, $script:AppName, 'OK', 'Warning') | Out-Null
    }
    finally {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $script:Busy = $false
    }
}

function Save-FormSettings {
    $s = [pscustomobject]@{ Ssid = $txtSsid.Text.Trim(); Password = $txtPass.Text; Band = [string]$cmbBand.SelectedItem; Watchdog = $chkWatch.Checked }
    Save-Settings $s
    $s
}

$btnStart.Add_Click({
    Invoke-Safe {
        $s = Save-FormSettings
        Write-Log "Настройка точки «$($s.Ssid)», диапазон $($s.Band)..."
        Set-HotspotConfig $s.Ssid $s.Password $s.Band
        Write-Log 'Включение раздачи...'
        [void](Start-Hotspot)
        $script:WantOn = $true
        Start-Sleep -Milliseconds 800
        [void](Update-Status)
    }
})

$btnStop.Add_Click({
    Invoke-Safe {
        $script:WantOn = $false
        Write-Log 'Выключение раздачи...'
        Stop-Hotspot
        [void](Update-Status)
    }
})

$btnDiag.Add_Click({
    Invoke-Safe {
        Write-Log 'Сбор диагностики...'
        $text = Get-Diagnostics
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Диагностика'; $f.Size = New-Object System.Drawing.Size(760, 600); $f.StartPosition = 'CenterParent'
        $tb = New-Object System.Windows.Forms.TextBox
        $tb.Multiline = $true; $tb.ScrollBars = 'Both'; $tb.WordWrap = $false; $tb.ReadOnly = $true; $tb.Dock = 'Fill'
        $tb.Font = New-Object System.Drawing.Font('Consolas', 9); $tb.Text = $text
        $f.Controls.Add($tb)
        [void]$f.ShowDialog($form)
    }
})

$chkPeerless.Add_Click({
    Invoke-Safe {
        Set-PeerlessTimeoutDisabled $chkPeerless.Checked
        Write-Log $(if ($chkPeerless.Checked) { 'Автовыключение без устройств отключено.' } else { 'Автовыключение без устройств включено (как по умолчанию).' })
    }
})

$chkAuto.Add_Click({
    Invoke-Safe {
        if ($chkAuto.Checked) { [void](Save-FormSettings) }
        Set-AutostartEnabled $chkAuto.Checked
        Write-Log $(if ($chkAuto.Checked) { "Автозапуск включён (задача «$script:TaskName»)." } else { 'Автозапуск выключен.' })
    }
})

$chkWatch.Add_Click({ [void](Save-FormSettings) })

$btnLegacy.Add_Click({
    Invoke-Safe {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "Резервный режим использует устаревшую «размещённую сеть» (netsh wlan hostednetwork) и общий доступ (ICS).`n`nОн работает только со старыми драйверами Wi-Fi. Используйте его, если обычный режим недоступен.`n`nПродолжить?",
            $script:AppName, 'YesNo', 'Question')
        if ($ans -ne 'Yes') { return }
        $s = Save-FormSettings
        Start-LegacyHotspot $s.Ssid $s.Password
    }
})

$btnLegacyStop.Add_Click({ Invoke-Safe { Stop-LegacyHotspot } })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 3000
$timer.Add_Tick({
    if ($script:Busy) { return }
    $script:Busy = $true
    try {
        $st = Update-Status
        $script:Tick++
        # сторож: каждые ~15 с, если пользователь включал раздачу
        if ($chkWatch.Checked -and $script:WantOn -and ($script:Tick % 5 -eq 0) -and -not $st.Error -and $st.State -eq 'Off') {
            Write-Log 'Раздача отключилась — включаю снова...'
            try { [void](Start-Hotspot) } catch { Write-Log "ОШИБКА: $($_.Exception.Message)" }
        }
    } catch {
        Write-Log "ОШИБКА: $($_.Exception.Message)"
    } finally { $script:Busy = $false }
})

$form.Add_Shown({
    if (-not $isAdmin) { Write-Log 'Запущено без прав администратора: часть опций недоступна. Используйте Start-WiFiHotspot.bat.' }
    try {
        $st = Update-Status
        if ($st.State -eq 'On') { $script:WantOn = $true }
        if (-not $txtPass.Text -and $st.Passphrase) { $txtPass.Text = $st.Passphrase }
    } catch { Write-Log $_.Exception.Message }
    $timer.Start()
})

$form.Add_FormClosing({
    $timer.Stop()
    [void](Save-FormSettings)
})

[void]$form.ShowDialog()
