<#
.SYNOPSIS
    WiFi Hotspot — раздача Wi-Fi с компьютера на Windows 10/11.
    Интерфейс: русский / oʻzbekcha / English.

.DESCRIPTION
    Компьютер подключён к Wi-Fi точке (роутеру) и раздаёт этот же интернет
    через собственную точку доступа (режим «Wi-Fi -> Wi-Fi», репитер).

    Основной режим: системный «Мобильный хот-спот» Windows через WinRT API
    (Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager).
    Резервный режим: «размещённая сеть» (netsh wlan hostednetwork) + ICS —
    только для старых драйверов, которые её поддерживают.

    Разработчик: Dilshod Imamaliyev (Дилшод Имамалиев), dilimshod@gmail.com

    Запуск: двойной щелчок по Start-WiFiHotspot.bat (GUI).
    Командная строка (Windows PowerShell 5.1):
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Start -Ssid "MyNet" -Password "12345678"
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Stop
        powershell -ExecutionPolicy Bypass -File WiFiHotspot.ps1 -Status -Lang en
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
    [string]$Band,
    [ValidateSet('ru', 'uz', 'en')]
    [string]$Lang
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    Write-Host 'Windows PowerShell 5.1 (powershell.exe) required, not PowerShell 7 (pwsh). Run Start-WiFiHotspot.bat.' -ForegroundColor Red
    exit 1
}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# --------------------------------------------------------------------------
#  О программе
# --------------------------------------------------------------------------
$script:AppName      = 'WiFi Hotspot'
$script:AppVersion   = '1.1'
$script:AppYear      = '2026'
$script:DevEmail     = 'dilimshod@gmail.com'

$script:SettingsDir  = Join-Path $env:APPDATA 'WiFiHotspot'
$script:SettingsFile = Join-Path $script:SettingsDir 'settings.json'
$script:TaskName     = 'WiFiHotspotAutostart'
$script:IcsRegPath   = 'HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings'

# --------------------------------------------------------------------------
#  Локализация: ru / uz (латиница) / en
#  В узбекских строках используются буквы ʻ (U+02BB) и ʼ (U+02BC):
#  в отличие от ‘ ’, PowerShell не считает их кавычками.
# --------------------------------------------------------------------------
$script:I18n = @{
ru = @{
    LangName = 'Русский'
    Timeout = 'Операция не завершилась за {0} с.'
    Cap_Enabled = 'доступна'
    Cap_DisabledByGroupPolicy = 'запрещена групповой политикой'
    Cap_DisabledByHardwareLimitation = 'не поддерживается Wi-Fi адаптером/драйвером'
    Cap_DisabledByOperator = 'запрещена оператором'
    Cap_DisabledBySku = 'не поддерживается этой редакцией Windows'
    Cap_DisabledByRequiredAppNotInstalled = 'нет требуемого приложения'
    Cap_DisabledDueToUnknownCause = 'недоступна по неизвестной причине'
    Cap_DisabledBySystemCapability = 'отключена системой'
    St_Success = 'успешно'
    St_Unknown = 'неизвестная ошибка'
    St_MobileBroadbandDeviceOff = 'модем выключен'
    St_WiFiDeviceOff = 'Wi-Fi выключен'
    St_EntitlementCheckTimeout = 'тайм-аут проверки оператора'
    St_EntitlementCheckFailure = 'оператор запретил раздачу'
    St_OperationInProgress = 'операция уже выполняется'
    St_BluetoothDeviceOff = 'Bluetooth выключен'
    St_NetworkLimitedConnectivity = 'ограниченное подключение к сети'
    State_On = 'ВКЛЮЧЕНА'
    State_Off = 'выключена'
    State_InTransition = 'переключается...'
    State_Unknown = 'неизвестно'
    NoInternet = 'Компьютер не подключён к интернету. Сначала подключитесь к Wi-Fi точке (роутеру).'
    NoInternetShort = 'нет подключения к интернету'
    CapDisabled = 'Раздача с подключения «{0}» недоступна: {1}. Попробуйте резервный режим (netsh) или USB Wi-Fi адаптер.'
    SsidLen = 'Имя сети (SSID) должно содержать от 1 до 32 символов.'
    PassLen = 'Пароль должен содержать от 8 до 63 символов.'
    BandUnsupported = 'Диапазон {0} ГГц не поддерживается адаптером — оставлен «Авто».'
    BandNoApi = 'Выбор диапазона недоступен в этой версии Windows (нужна Windows 10 версии 2004+). Пропущено.'
    AlreadyOn = 'Раздача уже включена.'
    Started = 'Раздача включена.'
    StartFail = 'Не удалось включить раздачу: {0}'
    AlreadyOff = 'Раздача уже выключена.'
    Stopped = 'Раздача выключена.'
    StopFail = 'Не удалось выключить раздачу: {0}'
    NeedAdmin = 'Нужны права администратора.'
    LegacyNoDriver = 'Драйвер не поддерживает размещённую сеть (hostednetwork). Резервный режим невозможен.'
    LegacyNoInternet = 'Не найдено подключение с доступом в интернет.'
    LegacyOn = 'ICS: «{0}» -> «{1}». Резервная раздача включена.'
    DiagWindows = 'Windows: {0} {1} (сборка {2})'
    DiagAdmin = 'Права администратора: {0}'
    Yes = 'да'
    No = 'нет'
    DiagUp = 'Интернет-подключение: {0}; Wi-Fi: {1}; SSID: {2}'
    DiagHotspot = 'Мобильный хот-спот: {0}'
    DiagNoUp = 'Интернет-подключение: НЕТ'
    DiagSvc = 'Служба icssvc: {0}'
    WatchStart = 'Сторожевой режим: проверка каждые 15 с. Ctrl+C — выход.'
    WatchRestart = 'Раздача выключилась — включаю снова...'
    Error = 'ОШИБКА: {0}'
    Title = '{0} — раздача Wi-Fi'
    AdminSuffix = ' (администратор)'
    LblLang = 'Язык:'
    BtnAbout = 'О программе'
    GrpState = 'Состояние'
    UpLabel = 'Источник интернета: {0}'
    StateLabel = 'Раздача: {0}'
    StateUnavailable = 'недоступна'
    LblSsid = 'Имя сети (SSID):'
    LblPass = 'Пароль (8–63):'
    ShowPass = 'показать'
    Generate = 'Сгенерировать'
    LblBand = 'Диапазон:'
    BandAuto = 'Авто'
    Band24 = '2,4 ГГц'
    Band5 = '5 ГГц'
    BandHint = '«Авто» — рекомендуется'
    BtnStart = '▶  Включить раздачу'
    BtnStop = '■  Выключить'
    BtnDiag = 'Диагностика'
    BtnWinSettings = 'Параметры Windows'
    ChkWatch = 'Автоматически включать снова, если раздача отключилась (сторож)'
    ChkPeerless = 'Не выключать раздачу, когда нет подключённых устройств'
    ChkAuto = 'Включать раздачу при входе в Windows (автозапуск)'
    BtnLegacy = 'Резервный режим (netsh)…'
    BtnLegacyStop = 'Остановить резервный'
    Clients = 'Подключённые устройства: {0}'
    ClientsOf = ' из {0}'
    ColMac = 'MAC-адрес'
    ColHost = 'Имя / IP'
    LblLog = 'Журнал:'
    StateChanged = 'Состояние: {0}'
    Configuring = 'Настройка точки «{0}», диапазон {1}...'
    Starting = 'Включение раздачи...'
    Stopping = 'Выключение раздачи...'
    CollectDiag = 'Сбор диагностики...'
    DiagTitle = 'Диагностика'
    PeerlessOff = 'Автовыключение без устройств отключено.'
    PeerlessOn = 'Автовыключение без устройств включено (как по умолчанию).'
    AutoOn = 'Автозапуск включён (задача «{0}»).'
    AutoOff = 'Автозапуск выключен.'
    LegacyConfirm = "Резервный режим использует устаревшую «размещённую сеть» (netsh wlan hostednetwork) и общий доступ (ICS).`n`nОн работает только со старыми драйверами Wi-Fi. Используйте его, если обычный режим недоступен.`n`nПродолжить?"
    NotAdminWarn = 'Запущено без прав администратора: часть опций недоступна. Используйте Start-WiFiHotspot.bat.'
    AboutTitle = 'О программе'
    AboutDesc = 'Раздача интернета с компьютера на Windows 10/11: компьютер подключён к Wi-Fi точке (роутеру) и раздаёт интернет через собственную точку доступа.'
    AboutVersion = 'Версия {0}'
    AboutDevLabel = 'Разработчик:'
    AboutDevName = 'Дилшод Имамалиев, PhD, доцент'
    AboutDevPos = 'Заведующий кафедрой «Yoʻl muhandisligi va telematikasi», Ташкентский государственный транспортный университет'
    AboutEmailLabel = 'E-mail:'
    Close = 'Закрыть'
}
uz = @{
    LangName = 'Oʻzbekcha'
    Timeout = 'Amal {0} soniyada yakunlanmadi.'
    Cap_Enabled = 'mavjud'
    Cap_DisabledByGroupPolicy = 'guruh siyosati bilan taqiqlangan'
    Cap_DisabledByHardwareLimitation = 'Wi-Fi adapter/drayver qoʻllab-quvvatlamaydi'
    Cap_DisabledByOperator = 'operator tomonidan taqiqlangan'
    Cap_DisabledBySku = 'Windowsning bu nashri qoʻllab-quvvatlamaydi'
    Cap_DisabledByRequiredAppNotInstalled = 'kerakli ilova oʻrnatilmagan'
    Cap_DisabledDueToUnknownCause = 'nomaʼlum sabab bilan mavjud emas'
    Cap_DisabledBySystemCapability = 'tizim tomonidan oʻchirilgan'
    St_Success = 'muvaffaqiyatli'
    St_Unknown = 'nomaʼlum xato'
    St_MobileBroadbandDeviceOff = 'modem oʻchirilgan'
    St_WiFiDeviceOff = 'Wi-Fi oʻchirilgan'
    St_EntitlementCheckTimeout = 'operator tekshiruvi vaqti tugadi'
    St_EntitlementCheckFailure = 'operator tarqatishni taqiqladi'
    St_OperationInProgress = 'amal allaqachon bajarilmoqda'
    St_BluetoothDeviceOff = 'Bluetooth oʻchirilgan'
    St_NetworkLimitedConnectivity = 'tarmoqqa ulanish cheklangan'
    State_On = 'YOQILGAN'
    State_Off = 'oʻchirilgan'
    State_InTransition = 'almashmoqda...'
    State_Unknown = 'nomaʼlum'
    NoInternet = 'Kompyuter internetga ulanmagan. Avval Wi-Fi nuqtasiga (routerga) ulaning.'
    NoInternetShort = 'internetga ulanish yoʻq'
    CapDisabled = '«{0}» ulanishidan tarqatish mumkin emas: {1}. Zaxira rejimini (netsh) yoki USB Wi-Fi adapterni sinab koʻring.'
    SsidLen = 'Tarmoq nomi (SSID) 1 dan 32 tagacha belgidan iborat boʻlishi kerak.'
    PassLen = 'Parol 8 dan 63 tagacha belgidan iborat boʻlishi kerak.'
    BandUnsupported = '{0} GGs diapazonini adapter qoʻllab-quvvatlamaydi — «Avto» qoldirildi.'
    BandNoApi = 'Diapazonni tanlash Windowsning bu versiyasida mavjud emas (Windows 10, 2004+ kerak). Oʻtkazib yuborildi.'
    AlreadyOn = 'Tarqatish allaqachon yoqilgan.'
    Started = 'Tarqatish yoqildi.'
    StartFail = 'Tarqatishni yoqib boʻlmadi: {0}'
    AlreadyOff = 'Tarqatish allaqachon oʻchirilgan.'
    Stopped = 'Tarqatish oʻchirildi.'
    StopFail = 'Tarqatishni oʻchirib boʻlmadi: {0}'
    NeedAdmin = 'Administrator huquqlari kerak.'
    LegacyNoDriver = 'Drayver joylashtirilgan tarmoqni (hostednetwork) qoʻllab-quvvatlamaydi. Zaxira rejimi imkonsiz.'
    LegacyNoInternet = 'Internetga ega ulanish topilmadi.'
    LegacyOn = 'ICS: «{0}» -> «{1}». Zaxira tarqatish yoqildi.'
    DiagWindows = 'Windows: {0} {1} (yigʻma {2})'
    DiagAdmin = 'Administrator huquqlari: {0}'
    Yes = 'ha'
    No = 'yoʻq'
    DiagUp = 'Internet ulanishi: {0}; Wi-Fi: {1}; SSID: {2}'
    DiagHotspot = 'Mobil hotspot: {0}'
    DiagNoUp = 'Internet ulanishi: YOʻQ'
    DiagSvc = 'icssvc xizmati: {0}'
    WatchStart = 'Kuzatuv rejimi: har 15 soniyada tekshiriladi. Chiqish — Ctrl+C.'
    WatchRestart = 'Tarqatish oʻchib qoldi — qayta yoqilmoqda...'
    Error = 'XATO: {0}'
    Title = '{0} — Wi-Fi tarqatish'
    AdminSuffix = ' (administrator)'
    LblLang = 'Til:'
    BtnAbout = 'Dastur haqida'
    GrpState = 'Holat'
    UpLabel = 'Internet manbai: {0}'
    StateLabel = 'Tarqatish: {0}'
    StateUnavailable = 'mavjud emas'
    LblSsid = 'Tarmoq nomi (SSID):'
    LblPass = 'Parol (8–63):'
    ShowPass = 'koʻrsatish'
    Generate = 'Yaratish'
    LblBand = 'Diapazon:'
    BandAuto = 'Avto'
    Band24 = '2,4 GGs'
    Band5 = '5 GGs'
    BandHint = '«Avto» tavsiya etiladi'
    BtnStart = '▶  Tarqatishni yoqish'
    BtnStop = '■  Oʻchirish'
    BtnDiag = 'Diagnostika'
    BtnWinSettings = 'Windows sozlamalari'
    ChkWatch = 'Tarqatish oʻchib qolsa, avtomatik qayta yoqish (kuzatuvchi)'
    ChkPeerless = 'Ulangan qurilmalar boʻlmaganda tarqatishni oʻchirmaslik'
    ChkAuto = 'Windowsga kirishda tarqatishni yoqish (avtoishga tushirish)'
    BtnLegacy = 'Zaxira rejimi (netsh)…'
    BtnLegacyStop = 'Zaxirani toʻxtatish'
    Clients = 'Ulangan qurilmalar: {0}'
    ClientsOf = ' / {0}'
    ColMac = 'MAC-manzil'
    ColHost = 'Nomi / IP'
    LblLog = 'Jurnal:'
    StateChanged = 'Holat: {0}'
    Configuring = '«{0}» nuqtasi sozlanmoqda, diapazon {1}...'
    Starting = 'Tarqatish yoqilmoqda...'
    Stopping = 'Tarqatish oʻchirilmoqda...'
    CollectDiag = 'Diagnostika maʼlumotlari yigʻilmoqda...'
    DiagTitle = 'Diagnostika'
    PeerlessOff = 'Qurilmalarsiz avtomatik oʻchish oʻchirildi.'
    PeerlessOn = 'Qurilmalarsiz avtomatik oʻchish yoqildi (standart holat).'
    AutoOn = 'Avtoishga tushirish yoqildi («{0}» vazifasi).'
    AutoOff = 'Avtoishga tushirish oʻchirildi.'
    LegacyConfirm = "Zaxira rejimi eskirgan «joylashtirilgan tarmoq» (netsh wlan hostednetwork) va umumiy kirish (ICS) dan foydalanadi.`n`nU faqat eski Wi-Fi drayverlari bilan ishlaydi. Oddiy rejim mavjud boʻlmaganda foydalaning.`n`nDavom etilsinmi?"
    NotAdminWarn = 'Administrator huquqlarisiz ishga tushirildi: ayrim imkoniyatlar mavjud emas. Start-WiFiHotspot.bat dan foydalaning.'
    AboutTitle = 'Dastur haqida'
    AboutDesc = 'Windows 10/11 kompyuteridan internet tarqatish: kompyuter Wi-Fi nuqtasiga (routerga) ulangan va internetni oʻz kirish nuqtasi orqali tarqatadi.'
    AboutVersion = 'Versiya {0}'
    AboutDevLabel = 'Ishlab chiquvchi:'
    AboutDevName = 'Dilshod Imamaliyev, PhD, dotsent'
    AboutDevPos = 'Toshkent davlat transport universiteti, «Yoʻl muhandisligi va telematikasi» kafedrasi mudiri'
    AboutEmailLabel = 'E-mail:'
    Close = 'Yopish'
}
en = @{
    LangName = 'English'
    Timeout = 'The operation did not finish within {0} s.'
    Cap_Enabled = 'available'
    Cap_DisabledByGroupPolicy = 'blocked by Group Policy'
    Cap_DisabledByHardwareLimitation = 'not supported by the Wi-Fi adapter/driver'
    Cap_DisabledByOperator = 'blocked by the operator'
    Cap_DisabledBySku = 'not supported by this Windows edition'
    Cap_DisabledByRequiredAppNotInstalled = 'a required app is not installed'
    Cap_DisabledDueToUnknownCause = 'unavailable for an unknown reason'
    Cap_DisabledBySystemCapability = 'disabled by the system'
    St_Success = 'success'
    St_Unknown = 'unknown error'
    St_MobileBroadbandDeviceOff = 'mobile broadband device is off'
    St_WiFiDeviceOff = 'Wi-Fi is off'
    St_EntitlementCheckTimeout = 'operator entitlement check timed out'
    St_EntitlementCheckFailure = 'operator denied sharing'
    St_OperationInProgress = 'operation already in progress'
    St_BluetoothDeviceOff = 'Bluetooth is off'
    St_NetworkLimitedConnectivity = 'limited network connectivity'
    State_On = 'ON'
    State_Off = 'off'
    State_InTransition = 'switching...'
    State_Unknown = 'unknown'
    NoInternet = 'The computer is not connected to the internet. Connect to a Wi-Fi access point (router) first.'
    NoInternetShort = 'no internet connection'
    CapDisabled = 'Sharing from connection "{0}" is unavailable: {1}. Try legacy mode (netsh) or a USB Wi-Fi adapter.'
    SsidLen = 'The network name (SSID) must be 1 to 32 characters long.'
    PassLen = 'The password must be 8 to 63 characters long.'
    BandUnsupported = 'The {0} GHz band is not supported by the adapter; "Auto" is used.'
    BandNoApi = 'Band selection is not available in this Windows version (Windows 10 version 2004+ required). Skipped.'
    AlreadyOn = 'Sharing is already on.'
    Started = 'Sharing is on.'
    StartFail = 'Could not turn sharing on: {0}'
    AlreadyOff = 'Sharing is already off.'
    Stopped = 'Sharing is off.'
    StopFail = 'Could not turn sharing off: {0}'
    NeedAdmin = 'Administrator rights are required.'
    LegacyNoDriver = 'The driver does not support the hosted network. Legacy mode is not possible.'
    LegacyNoInternet = 'No connection with internet access was found.'
    LegacyOn = 'ICS: "{0}" -> "{1}". Legacy sharing is on.'
    DiagWindows = 'Windows: {0} {1} (build {2})'
    DiagAdmin = 'Administrator rights: {0}'
    Yes = 'yes'
    No = 'no'
    DiagUp = 'Internet connection: {0}; Wi-Fi: {1}; SSID: {2}'
    DiagHotspot = 'Mobile hotspot: {0}'
    DiagNoUp = 'Internet connection: NONE'
    DiagSvc = 'icssvc service: {0}'
    WatchStart = 'Watchdog mode: checking every 15 s. Press Ctrl+C to exit.'
    WatchRestart = 'Sharing turned off; turning it on again...'
    Error = 'ERROR: {0}'
    Title = '{0} — Wi-Fi sharing'
    AdminSuffix = ' (administrator)'
    LblLang = 'Language:'
    BtnAbout = 'About'
    GrpState = 'Status'
    UpLabel = 'Internet source: {0}'
    StateLabel = 'Sharing: {0}'
    StateUnavailable = 'unavailable'
    LblSsid = 'Network name (SSID):'
    LblPass = 'Password (8–63):'
    ShowPass = 'show'
    Generate = 'Generate'
    LblBand = 'Band:'
    BandAuto = 'Auto'
    Band24 = '2.4 GHz'
    Band5 = '5 GHz'
    BandHint = '"Auto" is recommended'
    BtnStart = '▶  Start sharing'
    BtnStop = '■  Stop'
    BtnDiag = 'Diagnostics'
    BtnWinSettings = 'Windows settings'
    ChkWatch = 'Turn sharing on again automatically if it switches off (watchdog)'
    ChkPeerless = 'Keep sharing on when no devices are connected'
    ChkAuto = 'Start sharing when I sign in to Windows (autostart)'
    BtnLegacy = 'Legacy mode (netsh)…'
    BtnLegacyStop = 'Stop legacy mode'
    Clients = 'Connected devices: {0}'
    ClientsOf = ' of {0}'
    ColMac = 'MAC address'
    ColHost = 'Name / IP'
    LblLog = 'Log:'
    StateChanged = 'Status: {0}'
    Configuring = 'Configuring access point "{0}", band {1}...'
    Starting = 'Turning sharing on...'
    Stopping = 'Turning sharing off...'
    CollectDiag = 'Collecting diagnostics...'
    DiagTitle = 'Diagnostics'
    PeerlessOff = 'Auto-off when no devices are connected is disabled.'
    PeerlessOn = 'Auto-off when no devices are connected is enabled (Windows default).'
    AutoOn = 'Autostart is on (task "{0}").'
    AutoOff = 'Autostart is off.'
    LegacyConfirm = "Legacy mode uses the deprecated hosted network (netsh wlan hostednetwork) and Internet Connection Sharing (ICS).`n`nIt works only with older Wi-Fi drivers. Use it when the normal mode is unavailable.`n`nContinue?"
    NotAdminWarn = 'Running without administrator rights: some options are unavailable. Use Start-WiFiHotspot.bat.'
    AboutTitle = 'About'
    AboutDesc = 'Internet sharing from a Windows 10/11 computer: the computer is connected to a Wi-Fi access point (router) and shares the internet through its own access point.'
    AboutVersion = 'Version {0}'
    AboutDevLabel = 'Developer:'
    AboutDevName = 'Dilshod Imamaliyev, PhD, Associate Professor'
    AboutDevPos = 'Head of the Department of Road Engineering and Telematics, Tashkent State Transport University'
    AboutEmailLabel = 'E-mail:'
    Close = 'Close'
}
}
$script:LangCodes = @('ru', 'uz', 'en')
$script:Lang = 'ru'

function T([string]$Key) {
    $s = $script:I18n[$script:Lang][$Key]
    if ($null -eq $s) { $s = $script:I18n['en'][$Key] }
    if ($null -eq $s) { $s = $Key }
    if ($args.Count -gt 0) { $s -f $args } else { $s }
}

# Текст по значению перечисления WinRT (Cap_*, St_*, State_*)
function TEnum([string]$Prefix, $Value) {
    $k = "$Prefix$Value"
    if ($script:I18n[$script:Lang].ContainsKey($k)) { T $k } else { "$Value" }
}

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
        if ([DateTime]::Now -gt $deadline) { throw (T 'Timeout' $TimeoutSec) }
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
    if ($null -eq $up) { throw (T 'NoInternet') }
    $cap = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($up.Profile)
    if ("$cap" -ne 'Enabled') { throw (T 'CapDisabled' $up.Name (TEnum 'Cap_' $cap)) }
    [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::CreateFromConnectionProfile($up.Profile)
}

function Get-HotspotStatus {
    $up = Get-UpstreamInfo
    $upText = T 'NoInternetShort'
    if ($up) { $upText = if ($up.Ssid) { "$($up.Name) (Wi-Fi: $($up.Ssid))" } else { $up.Name } }
    $result = [ordered]@{
        Upstream     = $upText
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
    if ([string]::IsNullOrWhiteSpace($NewSsid) -or $NewSsid.Length -gt 32) { throw (T 'SsidLen') }
    if ($NewPassword.Length -lt 8 -or $NewPassword.Length -gt 63) { throw (T 'PassLen') }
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
                Write-Log (T 'BandUnsupported' $NewBand)
                $cfg.Band = $bandEnum::Auto
            }
        } catch {
            Write-Log (T 'BandNoApi')
        }
    }
    Wait-WinRtAction ($tm.ConfigureAccessPointAsync($cfg))
}

function Start-Hotspot {
    $tm = Get-TetheringManager
    if ("$($tm.TetheringOperationalState)" -eq 'On') { Write-Log (T 'AlreadyOn'); return $true }
    $r = Wait-WinRtOperation ($tm.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -eq 'Success') { Write-Log (T 'Started'); return $true }
    $msg = TEnum 'St_' $r.Status
    if ($r.AdditionalErrorMessage) { $msg += " ($($r.AdditionalErrorMessage))" }
    throw (T 'StartFail' $msg)
}

function Stop-Hotspot {
    $tm = Get-TetheringManager
    if ("$($tm.TetheringOperationalState)" -eq 'Off') { Write-Log (T 'AlreadyOff'); return }
    $r = Wait-WinRtOperation ($tm.StopTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
    if ("$($r.Status)" -eq 'Success') { Write-Log (T 'Stopped') }
    else { throw (T 'StopFail' "$(TEnum 'St_' $r.Status) $($r.AdditionalErrorMessage)") }
}

# Windows сама выключает хот-спот, если к нему никто не подключён (обычно через 5 мин).
function Get-PeerlessTimeoutDisabled {
    try { (Get-ItemProperty -Path $script:IcsRegPath -Name PeerlessTimeoutEnabled -ErrorAction Stop).PeerlessTimeoutEnabled -eq 0 }
    catch { $false }
}
function Set-PeerlessTimeoutDisabled([bool]$Disabled) {
    if (-not (Test-IsAdmin)) { throw (T 'NeedAdmin') }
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
    if (-not (Test-IsAdmin)) { throw (T 'NeedAdmin') }
    if ($NewPassword.Length -lt 8 -or $NewPassword.Length -gt 63) { throw (T 'PassLen') }
    Write-Log (Invoke-Netsh "wlan set hostednetwork mode=allow ssid=`"$NewSsid`" key=`"$NewPassword`" keyUsage=persistent")
    Write-Log (Invoke-Netsh 'wlan start hostednetwork')
    $virt = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -like '*Hosted Network*' } | Select-Object -First 1
    if (-not $virt) { throw (T 'LegacyNoDriver') }
    $pub = Get-NetConnectionProfile | Where-Object { $_.IPv4Connectivity -eq 'Internet' -and $_.InterfaceAlias -ne $virt.Name } | Select-Object -First 1
    if (-not $pub) { throw (T 'LegacyNoInternet') }
    Set-IcsSharing -PublicName $pub.InterfaceAlias -PrivateName $virt.Name -Enable $true
    Write-Log (T 'LegacyOn' $pub.InterfaceAlias $virt.Name)
}

function Stop-LegacyHotspot {
    if (-not (Test-IsAdmin)) { throw (T 'NeedAdmin') }
    try { Set-IcsSharing -PublicName '' -PrivateName '' -Enable $false } catch { Write-Log "ICS: $($_.Exception.Message)" }
    Write-Log (Invoke-Netsh 'wlan stop hostednetwork')
}

function Get-Diagnostics {
    $sb = New-Object System.Text.StringBuilder
    $os = Get-CimInstance Win32_OperatingSystem
    [void]$sb.AppendLine("$script:AppName $script:AppVersion")
    [void]$sb.AppendLine((T 'DiagWindows' $os.Caption $os.Version $os.BuildNumber))
    [void]$sb.AppendLine((T 'DiagAdmin' $(if (Test-IsAdmin) { T 'Yes' } else { T 'No' })))
    $up = Get-UpstreamInfo
    if ($up) {
        [void]$sb.AppendLine((T 'DiagUp' $up.Name $up.IsWlan $up.Ssid))
        $cap = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]::GetTetheringCapabilityFromConnectionProfile($up.Profile)
        [void]$sb.AppendLine((T 'DiagHotspot' (TEnum 'Cap_' $cap)))
    } else {
        [void]$sb.AppendLine((T 'DiagNoUp'))
    }
    [void]$sb.AppendLine((T 'DiagSvc' (Get-Service icssvc -ErrorAction SilentlyContinue).Status))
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
function Get-DefaultLang {
    $c = (Get-UICulture).TwoLetterISOLanguageName
    if ($script:LangCodes -contains $c) { $c } else { 'ru' }
}

function Get-Settings {
    $s = [ordered]@{ Ssid = "Hotspot-$env:COMPUTERNAME"; Password = ''; Band = 'Auto'; Watchdog = $true; Lang = (Get-DefaultLang) }
    if (Test-Path $script:SettingsFile) {
        try {
            $j = Get-Content $script:SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @('Ssid', 'Password', 'Band', 'Watchdog', 'Lang')) {
                if ($j.PSObject.Properties[$k]) { $s[$k] = $j.$k }
            }
        } catch { }
    }
    if ($s.Ssid.Length -gt 32) { $s.Ssid = $s.Ssid.Substring(0, 32) }
    if ($script:LangCodes -notcontains $s.Lang) { $s.Lang = 'ru' }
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
    if (-not (Test-IsAdmin)) { throw (T 'NeedAdmin') }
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
$settings = Get-Settings
$script:Lang = if ($Lang) { $Lang } else { $settings.Lang }

if ($Start -or $Stop -or $Status) {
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
                Write-Log (T 'WatchStart')
                while ($true) {
                    Start-Sleep -Seconds 15
                    try {
                        $tm = Get-TetheringManager
                        if ("$($tm.TetheringOperationalState)" -eq 'Off') {
                            Write-Log (T 'WatchRestart')
                            [void](Start-Hotspot)
                        }
                    } catch { Write-Log $_.Exception.Message }
                }
            }
        }
        exit 0
    } catch {
        Write-Log (T 'Error' $_.Exception.Message)
        exit 2
    }
}

# --------------------------------------------------------------------------
#  Графический интерфейс
# --------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$isAdmin = Test-IsAdmin
$script:BandValues = @('Auto', '2.4', '5')

$form = New-Object System.Windows.Forms.Form
$form.Size = New-Object System.Drawing.Size(640, 756)
$form.MinimumSize = $form.Size
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

function New-Ctl([string]$Type, [int]$X, [int]$Y, [int]$W, [int]$H, $Parent = $form) {
    $c = New-Object "System.Windows.Forms.$Type"
    $c.Location = New-Object System.Drawing.Point($X, $Y)
    $c.Size = New-Object System.Drawing.Size($W, $H)
    $Parent.Controls.Add($c)
    $c
}

# --- язык и «О программе» ---
$lblLang = New-Ctl Label 16 12 80 22
$lblLang.TextAlign = 'MiddleLeft'
$cmbLang = New-Ctl ComboBox 100 10 150 24
$cmbLang.DropDownStyle = 'DropDownList'
foreach ($code in $script:LangCodes) { [void]$cmbLang.Items.Add($script:I18n[$code].LangName) }
$btnAbout = New-Ctl Button 472 8 140 28
$btnAbout.Anchor = 'Top,Right'

# --- состояние ---
$grpState = New-Ctl GroupBox 12 44 600 82
$grpState.Anchor = 'Top,Left,Right'
$lblUp = New-Ctl Label 12 22 575 22 $grpState
$lblState = New-Ctl Label 12 48 575 24 $grpState
$lblState.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)

# --- параметры сети ---
$lblSsid = New-Ctl Label 16 140 150 22
$txtSsid = New-Ctl TextBox 170 137 260 24
$txtSsid.MaxLength = 32
$txtSsid.Text = $settings.Ssid

$lblPass = New-Ctl Label 16 172 150 22
$txtPass = New-Ctl TextBox 170 169 260 24
$txtPass.MaxLength = 63
$txtPass.UseSystemPasswordChar = $true
$txtPass.Text = $settings.Password

$chkShow = New-Ctl CheckBox 440 170 170 22
$chkShow.Add_CheckedChanged({ $txtPass.UseSystemPasswordChar = -not $chkShow.Checked })

$btnGen = New-Ctl Button 440 136 150 26
$btnGen.Add_Click({
    $chars = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKMNPQRSTUVWXYZ23456789'.ToCharArray()
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $bytes = New-Object byte[] 12; $rng.GetBytes($bytes)
    $txtPass.Text = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    $chkShow.Checked = $true
})

$lblBand = New-Ctl Label 16 204 150 22
$cmbBand = New-Ctl ComboBox 170 201 260 24
$cmbBand.DropDownStyle = 'DropDownList'
$lblBandHint = New-Ctl Label 440 204 175 22
$lblBandHint.ForeColor = [System.Drawing.Color]::Gray

# --- кнопки ---
$btnStart = New-Ctl Button 16 240 190 38
$btnStart.BackColor = [System.Drawing.Color]::FromArgb(220, 245, 225)
$btnStop = New-Ctl Button 214 240 150 38
$btnDiag = New-Ctl Button 372 240 120 38
$btnSettings = New-Ctl Button 498 240 114 38
$btnSettings.Add_Click({ Start-Process 'ms-settings:network-mobilehotspot' })

# --- опции ---
$chkWatch = New-Ctl CheckBox 16 288 596 22
$chkWatch.Checked = [bool]$settings.Watchdog
$chkPeerless = New-Ctl CheckBox 16 312 596 22
$chkPeerless.Checked = Get-PeerlessTimeoutDisabled
$chkPeerless.Enabled = $isAdmin
$chkAuto = New-Ctl CheckBox 16 336 596 22
$chkAuto.Checked = Get-AutostartEnabled
$chkAuto.Enabled = $isAdmin
$btnLegacy = New-Ctl Button 16 362 210 28
$btnLegacy.Enabled = $isAdmin
$btnLegacyStop = New-Ctl Button 232 362 180 28
$btnLegacyStop.Enabled = $isAdmin

# --- клиенты ---
$lblClients = New-Ctl Label 16 400 400 22
$lvClients = New-Ctl ListView 16 424 596 110
$lvClients.View = 'Details'; $lvClients.FullRowSelect = $true; $lvClients.GridLines = $true
$lvClients.Anchor = 'Top,Left,Right'
[void]$lvClients.Columns.Add('', 170)
[void]$lvClients.Columns.Add('', 400)

# --- журнал ---
$lblLog = New-Ctl Label 16 542 200 22
$txtLog = New-Ctl TextBox 16 566 596 136
$txtLog.Multiline = $true; $txtLog.ScrollBars = 'Vertical'; $txtLog.ReadOnly = $true
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)
$txtLog.Anchor = 'Top,Bottom,Left,Right'
$script:LogBox = $txtLog

# --- логика ---
$script:WantOn    = $false
$script:Busy      = $false
$script:LastState = ''
$script:LastSt    = $null
$script:Tick      = 0

function Set-ClientsLabel($st) {
    $t = T 'Clients' $st.ClientCount
    if ($st.MaxClients) { $t += (T 'ClientsOf' $st.MaxClients) }
    $lblClients.Text = $t
}

function Show-State($st) {
    $lblUp.Text = T 'UpLabel' $st.Upstream
    if ($st.Error) {
        $lblState.Text = T 'StateLabel' (T 'StateUnavailable')
        $lblState.ForeColor = [System.Drawing.Color]::Firebrick
    } else {
        $t = TEnum 'State_' $st.State
        if ($st.State -eq 'On') { $t += "   «$($st.Ssid)»" }
        $lblState.Text = T 'StateLabel' $t
        $lblState.ForeColor = if ($st.State -eq 'On') { [System.Drawing.Color]::ForestGreen } else { [System.Drawing.Color]::DimGray }
    }
    Set-ClientsLabel $st
}

# Применить выбранный язык ко всем элементам окна
function Set-UiLanguage([string]$Code) {
    $script:Lang = $Code
    $form.Text = (T 'Title' $script:AppName) + $(if ($isAdmin) { T 'AdminSuffix' } else { '' })
    $lblLang.Text = T 'LblLang'
    $btnAbout.Text = T 'BtnAbout'
    $grpState.Text = T 'GrpState'
    $lblSsid.Text = T 'LblSsid'
    $lblPass.Text = T 'LblPass'
    $chkShow.Text = T 'ShowPass'
    $btnGen.Text = T 'Generate'
    $lblBand.Text = T 'LblBand'
    $sel = [Math]::Max(0, $cmbBand.SelectedIndex)
    $cmbBand.Items.Clear()
    [void]$cmbBand.Items.AddRange(@((T 'BandAuto'), (T 'Band24'), (T 'Band5')))
    $cmbBand.SelectedIndex = $sel
    $lblBandHint.Text = T 'BandHint'
    $btnStart.Text = T 'BtnStart'
    $btnStop.Text = T 'BtnStop'
    $btnDiag.Text = T 'BtnDiag'
    $btnSettings.Text = T 'BtnWinSettings'
    $chkWatch.Text = T 'ChkWatch'
    $chkPeerless.Text = T 'ChkPeerless'
    $chkAuto.Text = T 'ChkAuto'
    $btnLegacy.Text = T 'BtnLegacy'
    $btnLegacyStop.Text = T 'BtnLegacyStop'
    $lvClients.Columns[0].Text = T 'ColMac'
    $lvClients.Columns[1].Text = T 'ColHost'
    $lblLog.Text = T 'LblLog'
    if ($script:LastSt) { Show-State $script:LastSt }
    else {
        $lblUp.Text = T 'UpLabel' '...'
        $lblState.Text = T 'StateLabel' '...'
        $lblClients.Text = T 'Clients' 0
    }
}

function Update-Status {
    $st = Get-HotspotStatus
    $script:LastSt = $st
    Show-State $st
    if ($st.Error) {
        if ($script:LastState -ne "ERR:$($st.Error)") { Write-Log $st.Error }
        $script:LastState = "ERR:$($st.Error)"
    } else {
        if ($script:LastState -and $script:LastState -ne $st.State) { Write-Log (T 'StateChanged' (TEnum 'State_' $st.State)) }
        $script:LastState = $st.State
    }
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
        Write-Log (T 'Error' $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, $script:AppName, 'OK', 'Warning') | Out-Null
    }
    finally {
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        $script:Busy = $false
    }
}

function Save-FormSettings {
    $s = [pscustomobject]@{
        Ssid     = $txtSsid.Text.Trim()
        Password = $txtPass.Text
        Band     = $script:BandValues[[Math]::Max(0, $cmbBand.SelectedIndex)]
        Watchdog = $chkWatch.Checked
        Lang     = $script:Lang
    }
    Save-Settings $s
    $s
}

function Show-About {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = T 'AboutTitle'
    $f.Size = New-Object System.Drawing.Size(520, 400)
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false
    $f.StartPosition = 'CenterParent'
    $f.Font = $form.Font

    $icon = New-Ctl Label 20 18 60 60 $f
    $icon.Text = [char]::ConvertFromUtf32(0x1F4F6)
    $icon.Font = New-Object System.Drawing.Font('Segoe UI Emoji', 28)

    $name = New-Ctl Label 90 20 400 32 $f
    $name.Text = $script:AppName
    $name.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)

    $ver = New-Ctl Label 92 54 400 22 $f
    $ver.Text = T 'AboutVersion' $script:AppVersion
    $ver.ForeColor = [System.Drawing.Color]::Gray

    $desc = New-Ctl Label 20 90 470 64 $f
    $desc.Text = T 'AboutDesc'

    $sep = New-Ctl Label 20 160 470 2 $f
    $sep.BorderStyle = 'Fixed3D'

    $devL = New-Ctl Label 20 172 470 22 $f
    $devL.Text = T 'AboutDevLabel'
    $devL.ForeColor = [System.Drawing.Color]::Gray

    $dev = New-Ctl Label 20 194 470 24 $f
    $dev.Text = T 'AboutDevName'
    $dev.Font = New-Object System.Drawing.Font('Segoe UI', 10.5, [System.Drawing.FontStyle]::Bold)

    $pos = New-Ctl Label 20 220 470 44 $f
    $pos.Text = T 'AboutDevPos'

    $mailL = New-Ctl Label 20 270 70 22 $f
    $mailL.Text = T 'AboutEmailLabel'
    $mail = New-Ctl LinkLabel 92 270 300 22 $f
    $mail.Text = $script:DevEmail
    $mail.Add_LinkClicked({ try { Start-Process "mailto:$($script:DevEmail)?subject=$([uri]::EscapeDataString("$script:AppName $script:AppVersion"))" } catch { } })

    $copy = New-Ctl Label 20 300 300 22 $f
    $copy.Text = "© $script:AppYear Dilshod Imamaliyev"
    $copy.ForeColor = [System.Drawing.Color]::Gray

    $ok = New-Ctl Button 390 318 100 30 $f
    $ok.Text = T 'Close'
    $ok.DialogResult = 'OK'
    $f.AcceptButton = $ok
    $f.CancelButton = $ok
    [void]$f.ShowDialog($form)
    $f.Dispose()
}

$cmbLang.Add_SelectedIndexChanged({
    $code = $script:LangCodes[$cmbLang.SelectedIndex]
    if ($code -ne $script:Lang -or -not $btnStart.Text) {
        Set-UiLanguage $code
        [void](Save-FormSettings)
    }
})

$btnAbout.Add_Click({ Show-About })

$btnStart.Add_Click({
    Invoke-Safe {
        $s = Save-FormSettings
        Write-Log (T 'Configuring' $s.Ssid $cmbBand.SelectedItem)
        Set-HotspotConfig $s.Ssid $s.Password $s.Band
        Write-Log (T 'Starting')
        [void](Start-Hotspot)
        $script:WantOn = $true
        Start-Sleep -Milliseconds 800
        [void](Update-Status)
    }
})

$btnStop.Add_Click({
    Invoke-Safe {
        $script:WantOn = $false
        Write-Log (T 'Stopping')
        Stop-Hotspot
        [void](Update-Status)
    }
})

$btnDiag.Add_Click({
    Invoke-Safe {
        Write-Log (T 'CollectDiag')
        $text = Get-Diagnostics
        $f = New-Object System.Windows.Forms.Form
        $f.Text = T 'DiagTitle'; $f.Size = New-Object System.Drawing.Size(760, 600); $f.StartPosition = 'CenterParent'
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
        Write-Log $(if ($chkPeerless.Checked) { T 'PeerlessOff' } else { T 'PeerlessOn' })
    }
})

$chkAuto.Add_Click({
    Invoke-Safe {
        if ($chkAuto.Checked) { [void](Save-FormSettings) }
        Set-AutostartEnabled $chkAuto.Checked
        Write-Log $(if ($chkAuto.Checked) { T 'AutoOn' $script:TaskName } else { T 'AutoOff' })
    }
})

$chkWatch.Add_Click({ [void](Save-FormSettings) })

$btnLegacy.Add_Click({
    Invoke-Safe {
        $ans = [System.Windows.Forms.MessageBox]::Show((T 'LegacyConfirm'), $script:AppName, 'YesNo', 'Question')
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
            Write-Log (T 'WatchRestart')
            try { [void](Start-Hotspot) } catch { Write-Log (T 'Error' $_.Exception.Message) }
        }
    } catch {
        Write-Log (T 'Error' $_.Exception.Message)
    } finally { $script:Busy = $false }
})

# начальная настройка языка и диапазона
$bandIdx = [Array]::IndexOf($script:BandValues, [string]$settings.Band)
[void]$cmbBand.Items.AddRange(@('', '', ''))
$cmbBand.SelectedIndex = [Math]::Max(0, $bandIdx)
Set-UiLanguage $script:Lang
$cmbLang.SelectedIndex = [Array]::IndexOf($script:LangCodes, $script:Lang)

$form.Add_Shown({
    if (-not $isAdmin) { Write-Log (T 'NotAdminWarn') }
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
