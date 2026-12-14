Unicode true
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "x64.nsh"
!include "LogicLib.nsh"
!define MUI_ICON "${APP_ICON}"
!define MUI_LANGDLL_ALLLANGUAGES
Name "Preview Generator"
OutFile "${SETUP_PATH}"
InstallDir "$APPDATA\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin"
ShowInstDetails nevershow
VIProductVersion "${VERSION}.0"
VIFileVersion "${VERSION}.0"
VIAddVersionKey /LANG=1033 "ProductName" "Preview Generator"
VIAddVersionKey /LANG=1033 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1033 "FileVersion" "${VERSION}.0"
VIAddVersionKey /LANG=1033 "FileDescription" "Preview Generator"
VIAddVersionKey /LANG=1033 "LegalCopyright" "Preview Generator"
!define MUI_WELCOMEPAGE_TEXT "$(Welcome)"
!insertmacro MUI_PAGE_WELCOME
!define MUI_DIRECTORYPAGE_TEXT_TOP "$(ChooseDirectory)"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_TEXT "$(Finish)"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_LANGUAGE "Polish"
!insertmacro MUI_LANGUAGE "English"
Var Backup
LangString ChooseDirectory ${LANG_POLISH} "Przy pierwszej instalacji zachowaj domyślną ścieżkę. Jeśli wtyczkę dodano ręcznie, podaj pełną ścieżkę jej dotychczasowego folderu PreviewGenerator.lrplugin."
LangString ChooseDirectory ${LANG_ENGLISH} "Keep the default path for a first install. For a manually added plug-in, enter the full path of the existing PreviewGenerator.lrplugin folder."
LangString Welcome ${LANG_POLISH} "Wtyczka generuje podglądy WebP i zapisuje oznaczenia w wybranym folderze. Zamknij Lightroom Classic przed instalacją.$\r$\n$\r$\nWersja próbna ${VERSION} dla Windows x64. Instalacja tylko dla bieżącego użytkownika."
LangString Welcome ${LANG_ENGLISH} "This plug-in creates WebP previews and saves ratings and selections in your chosen folder. Close Lightroom Classic before installing.$\r$\n$\r$\nPreview build ${VERSION} for Windows x64. Installed for the current user only."
LangString Finish ${LANG_POLISH} "Uruchom Lightroom Classic i zaznacz oryginały w jednym folderze. W menu Biblioteka → Dodatki do wtyczki wybierz Preview Generator – Generuj podglądy."
LangString Finish ${LANG_ENGLISH} "Open Lightroom Classic and select originals in one folder. Choose Library → Plug-in Extras → Preview Generator – Generate previews."
LangString Busy ${LANG_POLISH} "Zakończ generowanie podglądów i zamknij Lightroom Classic. Następnie ponów instalację. LR_SETUP_BUSY"
LangString Busy ${LANG_ENGLISH} "Finish generating previews and close Lightroom Classic, then retry. LR_SETUP_BUSY"
LangString Unsafe ${LANG_POLISH} "Nie można bezpiecznie użyć folderu instalacji. Sprawdź lokalizację i wcześniejszą wtyczkę. LR_SETUP_LOCATION"
LangString Unsafe ${LANG_ENGLISH} "Cannot safely use this directory. Check the installation path and existing plug-in. LR_SETUP_LOCATION"
LangString Failed ${LANG_POLISH} "Instalacja nie powiodła się. Sprawdź wolne miejsce i dostęp do katalogu wtyczek. LR_SETUP_WRITE"
LangString Failed ${LANG_ENGLISH} "Installation failed. Check free disk space and access to the plug-in directory. LR_SETUP_WRITE"
LangString Restore ${LANG_POLISH} "Zamknij Lightroom i przywróć poprzednią wersję z folderu $Backup. LR_SETUP_RESTORE"
LangString Restore ${LANG_ENGLISH} "Close Lightroom and restore the previous version from $Backup. LR_SETUP_RESTORE"
Var Stage
Var Parent
Var Saved

!macro verifyFile name hash
  Push "SHA2-256"
  Push "$Stage\${name}"
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 "${hash}" +2
  Goto failed
!macroend
!include "${PAYLOAD_INCLUDE}"

Function .onInit
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "Windows x64" /SD IDOK
    SetErrorLevel 1
    Abort
  ${EndIf}
  SetShellVarContext current
  IfSilent validate
  !insertmacro MUI_LANGDLL_DISPLAY
  validate:
  ; The isolated install test must never write to the real Adobe profile.
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/ISOLATED" $1
  IfErrors done
  StrCmp $INSTDIR "$APPDATA\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin" 0 done
  SetErrorLevel 10
  Abort
  done:
FunctionEnd

; Reject any reparse point in the full path before using a directory.
Function CheckPath
  Pop $0
  loop:
    System::Call 'kernel32::GetFileAttributesW(w r0)i.r1'
    ${If} $1 != -1
      IntOp $1 $1 & 0x400
      StrCmp $1 0 +3
      Push "0"
      Return
    ${EndIf}
    ${GetParent} "$0" $1
    StrCmp $1 "" done
    StrCmp $0 $1 done
    StrCpy $0 $1
    Goto loop
  done:
    Push "1"
FunctionEnd

Function CheckBusy
    nsProcessW::_FindProcess "Lightroom.exe"
    Pop $0
    StrCmp $0 603 +3
    Push "1"
    Return
    nsProcessW::_FindProcess "PreviewGeneratorWorker.exe"
    Pop $0
    StrCmp $0 603 +3
    Push "1"
    Return
    Push "0"
FunctionEnd

Section "Preview Generator"
  SetOverwrite off
  ${GetFileName} "$INSTDIR" $0
  StrCmp $0 "PreviewGenerator.lrplugin" +2
  Goto unsafe
  ${GetParent} "$INSTDIR" $Parent
  StrLen $0 $Parent
  IntCmp $0 155 +2 +2 unsafe
  Goto unsafe
  Push "$INSTDIR"
  Call CheckPath
  Pop $0
  StrCmp $0 "1" +2
  Goto unsafe
  System::Call 'kernel32::GetCurrentProcessId()i.r0'
  System::Call 'kernel32::GetTickCount()i.r1'
  StrCpy $Stage "$Parent\PreviewGenerator-$0-$1.pending"
  StrCpy $Backup "$Parent\PreviewGenerator-$0-$1.previous"
  StrCpy $Saved "0"
  IfFileExists "$Stage\*.*" unsafe
  IfFileExists "$Backup\*.*" unsafe
  System::Call 'kernel32::GetFileAttributesW(w "$INSTDIR")i.r0'
  ${If} $0 != -1
    Push "$INSTDIR\PreviewGenerator.owner"
    Call CheckPath
    Pop $0
    StrCmp $0 "1" +2
    Goto unsafe
    Push "SHA2-256"
    Push "$INSTDIR\PreviewGenerator.owner"
    StdUtils::HashFile /NOUNLOAD
    Pop $0
    StrCmp $0 "${OWNER_HASH}" +2
    Goto unsafe
    StrCpy $Saved "1"
  ${EndIf}
  Call CheckBusy
  Pop $0
  StrCmp $0 "0" +2
  Goto busy
  ClearErrors
  CreateDirectory "$Parent"
  IfErrors failed
  System::Call 'kernel32::CreateDirectoryW(w "$Stage",p 0)i.r0'
  StrCmp $0 "0" failed
  Push "$Stage"
  Call CheckPath
  Pop $0
  StrCmp $0 "1" +2
  Goto unsafe
  ClearErrors
  !insertmacro InstallPayload
  IfErrors failed
  SetOutPath "$Parent"
  Call CheckBusy
  Pop $0
  StrCmp $0 "0" +2
  Goto busy
  ClearErrors
  ${If} $Saved == "1"
    Rename "$INSTDIR" "$Backup"
    IfErrors failed
  ${EndIf}
  Rename "$Stage" "$INSTDIR"
  IfErrors rollback
  SetErrorLevel 0
  Goto done
  rollback:
    ${If} $Saved == "1"
      ClearErrors
      Rename "$Backup" "$INSTDIR"
      IfErrors restore
    ${EndIf}
    Goto failed
  restore:
    MessageBox MB_OK|MB_ICONSTOP "$(Restore)" /SD IDOK
    SetErrorLevel 5
    Abort
  busy:
    MessageBox MB_OK|MB_ICONSTOP "$(Busy)" /SD IDOK
    SetErrorLevel 4
    Abort
  unsafe:
    MessageBox MB_OK|MB_ICONSTOP "$(Unsafe)" /SD IDOK
    SetErrorLevel 2
    Abort
  failed:
    MessageBox MB_OK|MB_ICONSTOP "$(Failed)" /SD IDOK
    SetErrorLevel 3
    Abort
  done:
SectionEnd
