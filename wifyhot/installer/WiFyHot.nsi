; WiFyHot — установщик (NSIS 3, Unicode)
; WiFyHot — программа раздачи интернета через WiFi
; Разработчик: Дилшод Имамалиев, Ташкентский государственный транспортный университет
; E-mail: dilimshod@gmail.com
;
; Сборка: makensis installer/WiFyHot.nsi   (сначала build/build.sh -> dist/WiFyHot.exe)
; Результат: dist/WiFyHot-Setup-<версия>.exe

Unicode true
ManifestDPIAware true
SetCompressor /SOLID lzma

!define APP_NAME      "WiFyHot"
!ifndef APP_VERSION
  !define APP_VERSION "1.2.0"
!endif
!define APP_PUBLISHER "Dilshod Imamaliyev"
!define APP_EMAIL     "dilimshod@gmail.com"
!define APP_EXE       "WiFyHot.exe"
!define TASK_NAME     "WiFyHotAutostart"
!define UNINST_KEY    "Software\Microsoft\Windows\CurrentVersion\Uninstall\${APP_NAME}"
!define SRC           ".."

Name "${APP_NAME}"
OutFile "${SRC}\dist\${APP_NAME}-Setup-${APP_VERSION}.exe"
InstallDir "$PROGRAMFILES64\${APP_NAME}"
InstallDirRegKey HKLM "${UNINST_KEY}" "InstallLocation"
RequestExecutionLevel admin
BrandingText "${APP_NAME} ${APP_VERSION} — ${APP_EMAIL}"

VIProductVersion "${APP_VERSION}.0"
VIAddVersionKey /LANG=0 "ProductName"     "${APP_NAME}"
VIAddVersionKey /LANG=0 "ProductVersion"  "${APP_VERSION}"
VIAddVersionKey /LANG=0 "FileVersion"     "${APP_VERSION}"
VIAddVersionKey /LANG=0 "FileDescription" "${APP_NAME} Setup"
VIAddVersionKey /LANG=0 "CompanyName"     "Tashkent State Transport University"
VIAddVersionKey /LANG=0 "LegalCopyright"  "© 2026 ${APP_PUBLISHER}, ${APP_EMAIL}"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "WinVer.nsh"
!include "x64.nsh"

; ---------------------------------------------------------------------------
;  Оформление
; ---------------------------------------------------------------------------
!define MUI_ICON   "${SRC}\WiFyHot.ico"
!define MUI_UNICON "${SRC}\WiFyHot.ico"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_BITMAP          "header.bmp"
!define MUI_HEADERIMAGE_UNBITMAP        "header.bmp"
!define MUI_WELCOMEFINISHPAGE_BITMAP    "welcome.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP  "welcome.bmp"
!define MUI_ABORTWARNING
!define MUI_LANGDLL_REGISTRY_ROOT      HKLM
!define MUI_LANGDLL_REGISTRY_KEY       "${UNINST_KEY}"
!define MUI_LANGDLL_REGISTRY_VALUENAME "InstallerLanguage"
!define MUI_LANGDLL_ALLLANGUAGES

; ---------------------------------------------------------------------------
;  Страницы
; ---------------------------------------------------------------------------
!define MUI_WELCOMEPAGE_TEXT "$(WelcomeText)"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\${APP_EXE}"
!define MUI_FINISHPAGE_SHOWREADME "$INSTDIR\README.txt"
!define MUI_FINISHPAGE_SHOWREADME_NOTCHECKED
!define MUI_FINISHPAGE_SHOWREADME_TEXT "$(ShowReadme)"
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "Russian"
!insertmacro MUI_LANGUAGE "Uzbek"
!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_RESERVEFILE_LANGDLL

; ---------------------------------------------------------------------------
;  Тексты (ru / uz / en)
; ---------------------------------------------------------------------------
LangString WelcomeText ${LANG_RUSSIAN} "WiFyHot — программа раздачи интернета через WiFi.$\r$\n$\r$\nКомпьютер подключается к Wi-Fi роутеру и раздаёт интернет через собственную точку доступа.$\r$\n$\r$\nРазработчик: Дилшод Имамалиев, Ташкентский государственный транспортный университет$\r$\nE-mail: ${APP_EMAIL}$\r$\n$\r$\n$_CLICK"
LangString WelcomeText ${LANG_UZBEK}   "WiFyHot — WiFi orqali internet tarqatish dasturi.$\r$\n$\r$\nKompyuter Wi-Fi routerga ulanadi va internetni oʻz kirish nuqtasi orqali tarqatadi.$\r$\n$\r$\nIshlab chiquvchi: Dilshod Imamaliyev, Toshkent davlat transport universiteti$\r$\nE-mail: ${APP_EMAIL}$\r$\n$\r$\n$_CLICK"
LangString WelcomeText ${LANG_ENGLISH} "WiFyHot — internet sharing program over WiFi.$\r$\n$\r$\nThe computer connects to a Wi-Fi router and shares the internet through its own access point.$\r$\n$\r$\nDeveloper: Dilshod Imamaliyev, Tashkent State Transport University$\r$\nE-mail: ${APP_EMAIL}$\r$\n$\r$\n$_CLICK"

LangString SecAppName   ${LANG_RUSSIAN} "WiFyHot (обязательно)"
LangString SecAppName   ${LANG_UZBEK}   "WiFyHot (majburiy)"
LangString SecAppName   ${LANG_ENGLISH} "WiFyHot (required)"
LangString SecMenuName  ${LANG_RUSSIAN} "Ярлык в меню «Пуск»"
LangString SecMenuName  ${LANG_UZBEK}   "«Pusk» menyusida yorliq"
LangString SecMenuName  ${LANG_ENGLISH} "Start menu shortcut"
LangString SecDeskName  ${LANG_RUSSIAN} "Ярлык на рабочем столе"
LangString SecDeskName  ${LANG_UZBEK}   "Ish stolida yorliq"
LangString SecDeskName  ${LANG_ENGLISH} "Desktop shortcut"

LangString SecAppDesc   ${LANG_RUSSIAN} "Программа WiFyHot, иконка и инструкция."
LangString SecAppDesc   ${LANG_UZBEK}   "WiFyHot dasturi, belgi va qoʻllanma."
LangString SecAppDesc   ${LANG_ENGLISH} "The WiFyHot program, icon and manual."
LangString SecMenuDesc  ${LANG_RUSSIAN} "Добавить WiFyHot и удаление программы в меню «Пуск»."
LangString SecMenuDesc  ${LANG_UZBEK}   "«Pusk» menyusiga WiFyHot va oʻchirish yorliqlarini qoʻshish."
LangString SecMenuDesc  ${LANG_ENGLISH} "Add WiFyHot and its uninstaller to the Start menu."
LangString SecDeskDesc  ${LANG_RUSSIAN} "Создать ярлык WiFyHot на рабочем столе."
LangString SecDeskDesc  ${LANG_UZBEK}   "Ish stolida WiFyHot yorligʻini yaratish."
LangString SecDeskDesc  ${LANG_ENGLISH} "Create a WiFyHot shortcut on the desktop."

LangString ShowReadme   ${LANG_RUSSIAN} "Открыть инструкцию"
LangString ShowReadme   ${LANG_UZBEK}   "Qoʻllanmani ochish"
LangString ShowReadme   ${LANG_ENGLISH} "Open the manual"
LangString Uninstall    ${LANG_RUSSIAN} "Удалить WiFyHot"
LangString Uninstall    ${LANG_UZBEK}   "WiFyHot ni oʻchirish"
LangString Uninstall    ${LANG_ENGLISH} "Uninstall WiFyHot"
LangString AppComment   ${LANG_RUSSIAN} "Программа раздачи интернета через WiFi"
LangString AppComment   ${LANG_UZBEK}   "WiFi orqali internet tarqatish dasturi"
LangString AppComment   ${LANG_ENGLISH} "Internet sharing program over WiFi"

LangString NeedWin10    ${LANG_RUSSIAN} "Для WiFyHot нужна Windows 10 или Windows 11."
LangString NeedWin10    ${LANG_UZBEK}   "WiFyHot uchun Windows 10 yoki Windows 11 kerak."
LangString NeedWin10    ${LANG_ENGLISH} "WiFyHot requires Windows 10 or Windows 11."
LangString NeedNet48    ${LANG_RUSSIAN} "Не найден .NET Framework 4.8, без него WiFyHot не запустится.$\r$\nЕго можно установить через Центр обновления Windows или с сайта Microsoft.$\r$\n$\r$\nПродолжить установку?"
LangString NeedNet48    ${LANG_UZBEK}   ".NET Framework 4.8 topilmadi, usiz WiFyHot ishga tushmaydi.$\r$\nUni Windows yangilanish markazi yoki Microsoft saytidan oʻrnatish mumkin.$\r$\n$\r$\nOʻrnatish davom ettirilsinmi?"
LangString NeedNet48    ${LANG_ENGLISH} ".NET Framework 4.8 was not found; WiFyHot will not start without it.$\r$\nInstall it from Windows Update or the Microsoft website.$\r$\n$\r$\nContinue the installation?"
LangString DelSettings  ${LANG_RUSSIAN} "Удалить также настройки WiFyHot (имя сети, пароль, язык)?"
LangString DelSettings  ${LANG_UZBEK}   "WiFyHot sozlamalari ham oʻchirilsinmi (tarmoq nomi, parol, til)?"
LangString DelSettings  ${LANG_ENGLISH} "Also delete the WiFyHot settings (network name, password, language)?"

; ---------------------------------------------------------------------------
;  Установка
; ---------------------------------------------------------------------------
Function .onInit
  ${IfNot} ${AtLeastWin10}
    MessageBox MB_OK|MB_ICONSTOP "$(NeedWin10)"
    Abort
  ${EndIf}
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
  !insertmacro MUI_LANGDLL_DISPLAY
  ; .NET Framework 4.8: Release >= 528040
  ReadRegDWORD $0 HKLM "SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full" "Release"
  ${If} $0 < 528040
    MessageBox MB_YESNO|MB_ICONEXCLAMATION "$(NeedNet48)" /SD IDYES IDYES +2
    Abort
  ${EndIf}
FunctionEnd

Section "!$(SecAppName)" SecApp
  SectionIn RO
  SetShellVarContext all
  SetOutPath "$INSTDIR"
  File "${SRC}\dist\${APP_EXE}"
  File "${SRC}\WiFyHot.ico"
  File "${SRC}\dist\README.txt"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  ; «Программы и компоненты»
  WriteRegStr   HKLM "${UNINST_KEY}" "DisplayName"          "${APP_NAME}"
  WriteRegStr   HKLM "${UNINST_KEY}" "DisplayVersion"       "${APP_VERSION}"
  WriteRegStr   HKLM "${UNINST_KEY}" "Publisher"            "${APP_PUBLISHER}"
  WriteRegStr   HKLM "${UNINST_KEY}" "Contact"              "${APP_EMAIL}"
  WriteRegStr   HKLM "${UNINST_KEY}" "HelpLink"             "mailto:${APP_EMAIL}"
  WriteRegStr   HKLM "${UNINST_KEY}" "Comments"             "$(AppComment)"
  WriteRegStr   HKLM "${UNINST_KEY}" "DisplayIcon"          "$INSTDIR\${APP_EXE},0"
  WriteRegStr   HKLM "${UNINST_KEY}" "InstallLocation"      "$INSTDIR"
  WriteRegStr   HKLM "${UNINST_KEY}" "UninstallString"      '"$INSTDIR\Uninstall.exe"'
  WriteRegStr   HKLM "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKLM "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINST_KEY}" "NoRepair" 1
  WriteRegDWORD HKLM "${UNINST_KEY}" "EstimatedSize" 250
SectionEnd

Section "$(SecMenuName)" SecMenu
  SetShellVarContext all
  CreateDirectory "$SMPROGRAMS\${APP_NAME}"
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\WiFyHot.ico" 0 SW_SHOWNORMAL "" "$(AppComment)"
  CreateShortcut "$SMPROGRAMS\${APP_NAME}\$(Uninstall).lnk" "$INSTDIR\Uninstall.exe"
SectionEnd

Section "$(SecDeskName)" SecDesk
  SetShellVarContext all
  CreateShortcut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${APP_EXE}" "" "$INSTDIR\WiFyHot.ico" 0 SW_SHOWNORMAL "" "$(AppComment)"
SectionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecApp}  "$(SecAppDesc)"
  !insertmacro MUI_DESCRIPTION_TEXT ${SecMenu} "$(SecMenuDesc)"
  !insertmacro MUI_DESCRIPTION_TEXT ${SecDesk} "$(SecDeskDesc)"
!insertmacro MUI_FUNCTION_DESCRIPTION_END

; ---------------------------------------------------------------------------
;  Удаление
; ---------------------------------------------------------------------------
Function un.onInit
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
  !insertmacro MUI_UNGETLANGUAGE
FunctionEnd

Section "Uninstall"
  ; задача автозапуска, созданная программой
  nsExec::Exec 'schtasks.exe /Delete /TN "${TASK_NAME}" /F'
  Pop $0

  SetShellVarContext all
  Delete "$DESKTOP\${APP_NAME}.lnk"
  Delete "$SMPROGRAMS\${APP_NAME}\*.lnk"
  RMDir  "$SMPROGRAMS\${APP_NAME}"

  Delete "$INSTDIR\${APP_EXE}"
  Delete "$INSTDIR\WiFyHot.ico"
  Delete "$INSTDIR\README.txt"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir  "$INSTDIR"

  ; файлы, распакованные WiFyHot.exe, и (по желанию) настройки текущего пользователя
  SetShellVarContext current
  RMDir /r "$LOCALAPPDATA\${APP_NAME}"
  MessageBox MB_YESNO|MB_ICONQUESTION "$(DelSettings)" /SD IDNO IDNO +2
  RMDir /r "$APPDATA\${APP_NAME}"

  DeleteRegKey HKLM "${UNINST_KEY}"
SectionEnd
