Unicode true
RequestExecutionLevel user
ManifestDPIAware true
SetCompressor /SOLID lzma
!include "MUI2.nsh"
!include "FileFunc.nsh"
!include "x64.nsh"
!include "LogicLib.nsh"
!define MUI_ICON "${APP_ICON}"
!define MUI_UNICON "${APP_ICON}"
!define MUI_LANGDLL_ALLLANGUAGES
!define PLUGIN_DIR "PreviewGenerator.lrplugin"
!define DEFAULT_PLUGIN_DIR "$APPDATA\Adobe\Lightroom\Modules\${PLUGIN_DIR}"
!define PRESET_SUBDIR "Adobe\Lightroom\Export Presets\Preview Generator"
; Retain the package and installed path so setup can update an owned preset in place.
!define PRESET_FILE "Oryginały RAW + WebP.lrtemplate"
!define PRESET_OWNER_STREAM "PreviewGenerator.owner"
!define OWNER_FILE "PreviewGenerator.owner"
!define UNINSTALL_EXE "Uninstall-PreviewGenerator.exe"
!define UNINSTALL_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\com.previewgenerator.lightroom"
Name "Preview Generator"
OutFile "${SETUP_PATH}"
ShowInstDetails nevershow
ShowUninstDetails nevershow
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
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Polish"
!insertmacro MUI_LANGUAGE "English"
Var Backup
LangString ChooseDirectory ${LANG_POLISH} "Przy pierwszej instalacji zachowaj domyślną ścieżkę. Jeśli wtyczkę dodano ręcznie, podaj pełną ścieżkę jej dotychczasowego folderu PreviewGenerator.lrplugin."
LangString ChooseDirectory ${LANG_ENGLISH} "Keep the default path for a first install. For a manually added plug-in, enter the full path of the existing PreviewGenerator.lrplugin folder."
LangString Welcome ${LANG_POLISH} "Wtyczka generuje podglądy WebP i zapisuje oznaczenia w wybranym folderze. Zamknij Lightroom Classic przed instalacją.$\r$\n$\r$\nWersja próbna ${VERSION} dla Windows x64. Instalacja tylko dla bieżącego użytkownika."
LangString Welcome ${LANG_ENGLISH} "This plug-in creates WebP previews and saves ratings and selections in your chosen folder. Close Lightroom Classic before installing.$\r$\n$\r$\nPreview build ${VERSION} for Windows x64. Installed for the current user only."
LangString Finish ${LANG_POLISH} "Uruchom Lightroom Classic i zaznacz oryginały w jednym folderze. W menu Biblioteka → Dodatki do wtyczki wybierz Preview Generator – Generuj podglądy."
LangString Finish ${LANG_ENGLISH} "Open Lightroom Classic and select originals in one folder. Choose Library → Plug-in Extras → Preview Generator – Generate previews."
LangString LightroomBusy ${LANG_POLISH} "Lightroom Classic nadal działa. Zamknij program, a następnie wybierz Ponów. LR_SETUP_BUSY"
LangString LightroomBusy ${LANG_ENGLISH} "Lightroom Classic is still running. Close it and choose Retry. LR_SETUP_BUSY"
LangString WorkerBusy ${LANG_POLISH} "Preview Generator nadal generuje podglądy lub kończy pracę. Poczekaj i wybierz Ponów. LR_SETUP_WORKER_BUSY"
LangString WorkerBusy ${LANG_ENGLISH} "Preview Generator is still generating previews or finishing its work. Wait for it to finish and choose Retry. LR_SETUP_WORKER_BUSY"
LangString ProcessCheck ${LANG_POLISH} "Nie udało się sprawdzić, czy Lightroom Classic lub Preview Generator działa (kod $ProcessStatus). Spróbuj ponownie. LR_SETUP_PROCESS_CHECK"
LangString ProcessCheck ${LANG_ENGLISH} "Could not check whether Lightroom Classic or Preview Generator is running (code $ProcessStatus). Retry the check. LR_SETUP_PROCESS_CHECK"
LangString Unsafe ${LANG_POLISH} "Nie można bezpiecznie użyć folderu instalacji. Sprawdź lokalizację i wcześniejszą wtyczkę. LR_SETUP_LOCATION"
LangString Unsafe ${LANG_ENGLISH} "Cannot safely use this directory. Check the installation path and existing plug-in. LR_SETUP_LOCATION"
LangString Failed ${LANG_POLISH} "Instalacja nie powiodła się. Sprawdź wolne miejsce i dostęp do katalogu wtyczek. LR_SETUP_WRITE"
LangString Failed ${LANG_ENGLISH} "Installation failed. Check free disk space and access to the plug-in directory. LR_SETUP_WRITE"
LangString Restore ${LANG_POLISH} "Zamknij Lightroom i przywróć poprzednią wersję z folderu $Backup. LR_SETUP_RESTORE"
LangString Restore ${LANG_ENGLISH} "Close Lightroom and restore the previous version from $Backup. LR_SETUP_RESTORE"
LangString RegistryConflict ${LANG_POLISH} "Windows ma już wpis Preview Generator dla innego folderu. Wybierz folder zapisany przy poprzedniej instalacji albo odinstaluj ją w ustawieniach Windows. LR_SETUP_REGISTRY_LOCATION"
LangString RegistryConflict ${LANG_ENGLISH} "Windows already has a Preview Generator entry for another folder. Select the previously registered folder or uninstall it in Windows settings. LR_SETUP_REGISTRY_LOCATION"
LangString RegistryWrite ${LANG_POLISH} "Nie udało się zapisać wpisu Preview Generator w ustawieniach aplikacji Windows. Sprawdź dostęp do rejestru bieżącego użytkownika i ponów instalację. LR_SETUP_REGISTRY_WRITE"
LangString RegistryWrite ${LANG_ENGLISH} "Could not register Preview Generator in Windows app settings. Check the current user's registry permissions and try again. LR_SETUP_REGISTRY_WRITE"
LangString UninstallLocation ${LANG_POLISH} "Nie można potwierdzić, że to aktywna instalacja Preview Generator. Uruchom odinstalowanie z listy aplikacji w ustawieniach Windows. LR_UNINSTALL_LOCATION"
LangString UninstallLocation ${LANG_ENGLISH} "Could not verify the active Preview Generator installation. Start the uninstall from the list of apps in Windows settings. LR_UNINSTALL_LOCATION"
LangString UninstallFailed ${LANG_POLISH} "Nie udało się usunąć części plików lub wpisu Preview Generator. Zamknij programy używające folderu wtyczki i ponów odinstalowanie. LR_UNINSTALL_WRITE"
LangString UninstallFailed ${LANG_ENGLISH} "Could not remove some Preview Generator files or its Windows entry. Close any programs using the plug-in folder and retry. LR_UNINSTALL_WRITE"
LangString UninstallRestore ${LANG_POLISH} "Nie udało się przywrócić odinstalatora Preview Generator. Uruchom instalator i wybierz ten sam folder, aby odtworzyć odinstalator. LR_UNINSTALL_RESTORE"
LangString UninstallRestore ${LANG_ENGLISH} "Could not restore the Preview Generator uninstaller. Run setup with the same folder to rebuild it. LR_UNINSTALL_RESTORE"
LangString ConcurrentSetup ${LANG_POLISH} "Instalacja lub odinstalowanie Preview Generator już trwa. Zakończ je i uruchom tę operację ponownie. LR_SETUP_CONCURRENT"
LangString ConcurrentSetup ${LANG_ENGLISH} "Preview Generator is already being installed or uninstalled. Finish that operation and try again. LR_SETUP_CONCURRENT"
LangString PresetConflict ${LANG_POLISH} "Wtyczka jest zainstalowana. Istniejący preset eksportu został zachowany. LR_SETUP_PRESET_CONFLICT"
LangString PresetConflict ${LANG_ENGLISH} "The plug-in is installed. The existing export preset was kept. LR_SETUP_PRESET_CONFLICT"
LangString PresetWrite ${LANG_POLISH} "Wtyczka jest zainstalowana. Nie udało się dodać lub zaktualizować presetu „Podglądy WebP”. Sprawdź dostęp do pliku i katalogu $PresetDirectory, a następnie uruchom instalator ponownie. LR_SETUP_PRESET_WRITE"
LangString PresetWrite ${LANG_ENGLISH} "The plug-in is installed. Could not add or update the “Podglądy WebP” export preset. Check access to the file and to $PresetDirectory, then run setup again. LR_SETUP_PRESET_WRITE"
LangString PresetUninstall ${LANG_POLISH} "Nie udało się usunąć presetu eksportu. Zamknij program używający pliku lub sprawdź dostęp do folderu $PresetDirectory, a następnie ponów odinstalowanie. LR_UNINSTALL_PRESET_WRITE"
LangString PresetUninstall ${LANG_ENGLISH} "Could not remove the export preset. Close any program using the file or check access to $PresetDirectory, then retry uninstalling. LR_UNINSTALL_PRESET_WRITE"
Var Stage
Var Parent
Var Saved
Var Isolated
Var RegisteredPath
Var CleanupRoot
Var CleanupFailed
Var ExitCode
Var ProcessStatus
Var BusyMessage
Var UninstallerHash
Var PresetDirectory
Var PresetPath
Var PresetState
Var PresetTemporary
Var PresetCheckedHash
Var PresetPreviousHash
Var FreshOnly
Var CompleteOnly

!macro verifyFile name hash
  Push "SHA2-256"
  Push "$Stage\${name}"
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 "${hash}" +2
  Goto failed
!macroend
!include "${PAYLOAD_INCLUDE}"

!macro SetSessionMode prefix
Function ${prefix}SetSessionMode
  SetShellVarContext current
  SetRegView 64
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "Windows x64" /SD IDOK
    SetErrorLevel 1
    Quit
  ${EndIf}
  StrCpy $Isolated "0"
  StrCpy $PresetDirectory "$APPDATA\${PRESET_SUBDIR}"
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/ISOLATED" $1
  IfErrors normal
  SetSilent silent
  StrCpy $Isolated "1"
  System::Call 'kernel32::GetFullPathNameW(w "$INSTDIR", i ${NSIS_MAX_STRLEN}, w .r0, p 0) i.r2'
  IntCmp $2 0 invalid
  IntCmp $2 ${NSIS_MAX_STRLEN} invalid +1 invalid
  StrCpy $1 "$APPDATA\Adobe\Lightroom\Modules\"
  StrLen $2 $1
  StrCpy $0 $0 $2
  StrCmp $0 $1 invalid
  ReadEnvStr $1 APPDATA
  StrCmp $1 "" invalid
  System::Call 'kernel32::GetFullPathNameW(w r1, i ${NSIS_MAX_STRLEN}, w .r0, p 0) i.r2'
  IntCmp $2 0 invalid
  IntCmp $2 ${NSIS_MAX_STRLEN} invalid +1 invalid
  StrCmp $0 $1 0 invalid
  StrCmp $0 "$APPDATA" invalid
  StrCpy $PresetDirectory "$0\${PRESET_SUBDIR}"
  Return
  invalid:
    SetErrorLevel 10
    Quit
  normal:
  ; Keep concurrent installers and uninstallers away from the same user state.
  System::Call 'kernel32::SetLastError(i 0)'
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\com.previewgenerator.lightroom.setup") p.r0 ?e'
  Pop $1
  ${If} $0 == 0
  ${OrIf} $1 == 183
    MessageBox MB_OK|MB_ICONSTOP "$(ConcurrentSetup)" /SD IDOK
    SetErrorLevel 11
    Quit
  ${EndIf}
FunctionEnd
!macroend

!insertmacro SetSessionMode ""
!insertmacro SetSessionMode "un."

Function .onInit
  !ifdef BUILD_PORTABLE_UNINSTALLER
    ; Private build helper only. Never register or replace an installed plug-in.
    IfFileExists "$EXEDIR\${UNINSTALL_EXE}" build_error
    ClearErrors
    WriteUninstaller "$EXEDIR\${UNINSTALL_EXE}"
    IfErrors build_error
    SetErrorLevel 0
    Quit
    build_error:
    SetErrorLevel 1
    Quit
  !endif
  StrCpy $CompleteOnly 0
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/COMPLETE" $1
  IfErrors +2
  StrCpy $CompleteOnly 1
  StrCpy $FreshOnly 0
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/FRESH" $1
  IfErrors +2
  StrCpy $FreshOnly 1
  ; Leave InstallDir unset so a non-empty initial $INSTDIR comes from /D.
  Push $INSTDIR
  ${If} $INSTDIR == ""
    StrCpy $INSTDIR "${DEFAULT_PLUGIN_DIR}"
  ${EndIf}
  Call SetSessionMode
  Pop $0
  ${If} $Isolated == 0
  ${AndIf} $0 == ""
    Call SuggestRegisteredPath
  ${EndIf}
  IfSilent done
  !insertmacro MUI_LANGDLL_DISPLAY
  done:
FunctionEnd

Function un.onInit
  Call un.SetSessionMode
FunctionEnd

; Reject any reparse point in the full path before using a directory.
!macro CheckPath prefix
Function ${prefix}CheckPath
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
!macroend
!insertmacro CheckPath ""
!insertmacro CheckPath "un."

; The marker is written to a named stream of the temporary file. Publishing
; the file then publishes its ownership too, without claiming matching bytes
; that were already in the photographer's preset folder.
!macro CheckPreset prefix
Function ${prefix}CheckPreset
  Pop $R0
  StrCpy $PresetCheckedHash ""
  StrCpy $PresetState "unsafe"
  Push "$R0"
  Call ${prefix}CheckPath
  Pop $0
  StrCmp $0 1 0 done

  StrCpy $PresetState "blocked"
  System::Call 'kernel32::GetFileAttributesW(w R0) i.r0 ?e'
  Pop $1
  ${If} $0 == -1
    ${If} $1 == 2
    ${OrIf} $1 == 3
      StrCpy $PresetState "missing"
    ${EndIf}
    Return
  ${EndIf}
  IntOp $0 $0 & 0x10
  ${If} $0 != 0
    StrCpy $PresetState "occupied"
    Return
  ${EndIf}

  System::Call 'kernel32::CreateFileW(w "$R0:${PRESET_OWNER_STREAM}", i 0x80000000, i 7, p 0, i 3, i 0x80, p 0) p.r0 ?e'
  Pop $1
  ${If} $0 P= -1
    ${If} $1 == 2
    ${OrIf} $1 == 3
    ${OrIf} $1 == 123
      StrCpy $PresetState "occupied"
    ${EndIf}
    Return
  ${EndIf}
  ; Read one byte beyond the expected marker to reject trailing data.
  System::Call 'kernel32::ReadFile(p r0, m .r1, i 131, *i .r2, p 0) i.r3'
  System::Call 'kernel32::CloseHandle(p r0)'
  StrCmp $3 0 done
  StrCpy $PresetState "occupied"
  StrCmp $2 130 0 done
  StrCpy $0 $1 65
  StrCmp $0 "${OWNER_HASH}:" 0 done
  StrCpy $1 $1 "" 65
  StrLen $0 $1
  StrCmp $0 64 0 done
  StrCpy $PresetState "blocked"
  Push "SHA2-256"
  Push "$R0"
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 "error" done
  StrCmp $0 "invalid" done
  StrCpy $PresetState "occupied"
  StrCmp $0 $1 0 done
  StrCpy $PresetCheckedHash $0
  StrCpy $PresetState "owned"
  done:
FunctionEnd
!macroend
!insertmacro CheckPreset ""
!insertmacro CheckPreset "un."

Function InstallPreset
  StrCpy $PresetPath "$PresetDirectory\${PRESET_FILE}"
  StrCpy $PresetPreviousHash ""
  Push "$PresetPath"
  Call CheckPreset
  StrCmp $PresetState "occupied" conflict
  ${If} $PresetState == "owned"
    StrCmp $PresetCheckedHash "${PRESET_HASH}" done
    StrCpy $PresetPreviousHash $PresetCheckedHash
  ${ElseIf} $PresetState != "missing"
    Goto failed
  ${EndIf}

  ClearErrors
  CreateDirectory "$PresetDirectory"
  IfErrors failed
  Push "$PresetDirectory"
  Call CheckPath
  Pop $0
  StrCmp $0 1 0 failed
  ClearErrors
  GetTempFileName $PresetTemporary "$PresetDirectory"
  IfErrors failed
  System::Call 'kernel32::CopyFileW(w "$INSTDIR\ExportPresets\${PRESET_FILE}", w "$PresetTemporary", i 0) i.r0'
  StrCmp $0 0 clean_failed
  System::Call 'kernel32::CreateFileW(w "$PresetTemporary:${PRESET_OWNER_STREAM}", i 0x40000000, i 0, p 0, i 1, i 0x80, p 0) p.r0'
  ${If} $0 P= -1
    Goto clean_failed
  ${EndIf}
  ; Two 64-byte digests, a colon and the terminating NUL.
  System::Call 'kernel32::WriteFile(p r0, m "${OWNER_HASH}:${PRESET_HASH}", i 130, *i .r1, p 0) i.r2'
  System::Call 'kernel32::CloseHandle(p r0)'
  StrCmp $2 0 clean_failed
  StrCmp $1 130 0 clean_failed
  Push "$PresetTemporary"
  Call CheckPreset
  StrCmp $PresetState "owned" 0 clean_failed
  StrCmp $PresetCheckedHash "${PRESET_HASH}" 0 clean_failed

  ${If} $PresetPreviousHash != ""
    ; Recheck ownership and bytes after staging and just before replacement.
    Push "$PresetPath"
    Call CheckPreset
    StrCmp $PresetState "occupied" clean_conflict
    StrCmp $PresetState "owned" 0 clean_failed
    StrCmp $PresetCheckedHash "${PRESET_HASH}" clean_done
    StrCmp $PresetCheckedHash $PresetPreviousHash 0 clean_conflict
    ; Replace by a same-directory rename that carries the verified owner stream.
    System::Call 'kernel32::MoveFileExW(w "$PresetTemporary", w "$PresetPath", i 9) i.r0'
  ${Else}
    ; A new file may have appeared since the initial check.
    System::Call 'kernel32::MoveFileW(w "$PresetTemporary", w "$PresetPath") i.r0'
  ${EndIf}
  StrCmp $0 0 check_move_failed done
  check_move_failed:
    Delete "$PresetTemporary"
    Push "$PresetPath"
    Call CheckPreset
    ${If} $PresetState == "owned"
    ${AndIf} $PresetCheckedHash == "${PRESET_HASH}"
      Goto done
    ${EndIf}
    StrCmp $PresetState "occupied" conflict failed
  clean_done:
    Delete "$PresetTemporary"
    Goto done
  clean_conflict:
    Delete "$PresetTemporary"
    Goto conflict
  clean_failed:
    Delete "$PresetTemporary"
  failed:
    MessageBox MB_OK|MB_ICONEXCLAMATION "$(PresetWrite)" /SD IDOK
    StrCpy $ExitCode 13
    Return
  conflict:
    MessageBox MB_OK|MB_ICONEXCLAMATION "$(PresetConflict)" /SD IDOK
    ${If} $FreshOnly == "1"
      StrCpy $ExitCode 15
    ${EndIf}
  done:
FunctionEnd

Function un.RemovePreset
  StrCpy $PresetPath "$PresetDirectory\${PRESET_FILE}"
  Push "$PresetPath"
  Call un.CheckPreset
  StrCmp $PresetState "blocked" failed
  StrCmp $PresetState "owned" 0 done
  ClearErrors
  Delete "$PresetPath"
  IfErrors failed
  done:
    Return
  failed:
    StrCpy $CleanupFailed 1
FunctionEnd

!macro WaitUntilReady prefix
Function ${prefix}WaitUntilReady
  check:
  StrCpy $ExitCode 0
  nsProcessW::_FindProcess "Lightroom.exe"
  Pop $ProcessStatus
  ${If} $ProcessStatus == 0
    StrCpy $ExitCode 4
    StrCpy $BusyMessage "$(LightroomBusy)"
    Goto prompt
  ${ElseIf} $ProcessStatus != 603
    Goto check_failed
  ${EndIf}
  nsProcessW::_FindProcess "PreviewGeneratorWorker.exe"
  Pop $ProcessStatus
  ${If} $ProcessStatus == 0
    StrCpy $ExitCode 6
    StrCpy $BusyMessage "$(WorkerBusy)"
    Goto prompt
  ${ElseIf} $ProcessStatus == 603
    Return
  ${EndIf}
  check_failed:
  StrCpy $ExitCode 7
  StrCpy $BusyMessage "$(ProcessCheck)"
  prompt:
  MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "$BusyMessage" /SD IDCANCEL IDRETRY check
FunctionEnd
!macroend
!insertmacro WaitUntilReady ""
!insertmacro WaitUntilReady "un."

!macro CheckTarget prefix
Function ${prefix}CheckTarget
  StrCpy $Saved 2
  System::Call 'kernel32::GetFullPathNameW(w "$INSTDIR", i ${NSIS_MAX_STRLEN}, w .r0, p 0) i.r1'
  IntCmp $1 0 done
  IntCmp $1 ${NSIS_MAX_STRLEN} done +1 done
  StrCpy $INSTDIR $0
  ${GetFileName} "$INSTDIR" $0
  StrCmp $0 "${PLUGIN_DIR}" 0 done
  ${GetParent} "$INSTDIR" $Parent
  StrLen $0 $Parent
  IntCmp $0 155 +1 +1 done
  Push "$INSTDIR"
  Call ${prefix}CheckPath
  Pop $0
  StrCmp $0 1 0 done
  System::Call 'kernel32::GetFileAttributesW(w "$INSTDIR")i.r0 ?e'
  Pop $1
  ${If} $0 == -1
    ${If} $1 == 2
    ${OrIf} $1 == 3
      StrCpy $Saved 0
    ${EndIf}
    Return
  ${EndIf}
  Push "$INSTDIR\${OWNER_FILE}"
  Call ${prefix}CheckPath
  Pop $0
  StrCmp $0 1 0 done
  Push "SHA2-256"
  Push "$INSTDIR\${OWNER_FILE}"
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 "${OWNER_HASH}" 0 done
  StrCpy $Saved 1
  done:
FunctionEnd
!macroend
!insertmacro CheckTarget ""
!insertmacro CheckTarget "un."

Function SuggestRegisteredPath
  ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner"
  StrCmp $0 "${OWNER_HASH}" 0 done
  ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "InstallLocation"
  StrCmp $0 "" done
  StrCpy $INSTDIR $0
  Call CheckTarget
  ${If} $Saved == 2
    StrCpy $INSTDIR "${DEFAULT_PLUGIN_DIR}"
  ${EndIf}
  done:
FunctionEnd

; The payload inventory is generated by the build that embedded these files.
!macro removeFile name hash
  !if "${name}" != "${OWNER_FILE}"
    Push "${hash}"
    Push "$CleanupRoot\${name}"
    Call ${REMOVE_PREFIX}RemoveOwnedFile
  !endif
!macroend

!macro removeDirectory name
  Push "$CleanupRoot\${name}"
  Call ${REMOVE_PREFIX}CheckPath
  Pop $0
  ${If} $0 == 1
    RMDir "$CleanupRoot\${name}"
  ${EndIf}
!macroend

!macro RemoveOwnedFile prefix
Function ${prefix}RemoveOwnedFile
  Pop $R0
  Pop $R1
  Push $R0
  Call ${prefix}CheckPath
  Pop $0
  StrCmp $0 1 0 failed
  System::Call 'kernel32::GetFileAttributesW(w R0)i.r0 ?e'
  Pop $1
  ${If} $0 == -1
    ${If} $1 != 2
    ${AndIf} $1 != 3
      Goto failed
    ${EndIf}
    Return
  ${EndIf}
  IntOp $0 $0 & 0x10
  StrCmp $0 0 0 done
  Push "SHA2-256"
  Push $R0
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 "error" failed
  StrCmp $0 "invalid" failed
  StrCmp $0 $R1 0 done
  ClearErrors
  Delete "$R0"
  IfErrors failed
  done:
  Return
  failed:
  StrCpy $CleanupFailed 1
FunctionEnd
!macroend
!insertmacro RemoveOwnedFile ""
!insertmacro RemoveOwnedFile "un."

!macro WriteUninstallEntry
  ClearErrors
  WriteRegStr HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner" "${OWNER_HASH}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayName" "Preview Generator"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL_KEY}" "UninstallString" '$\"$INSTDIR\${UNINSTALL_EXE}$\"'
  WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayIcon" '$\"$INSTDIR\${UNINSTALL_EXE}$\",0'
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL_KEY}" "NoRepair" 1
!macroend

Function CleanStage
  StrCmp $CleanupRoot "" done
  Push "$CleanupRoot"
  Call CheckPath
  Pop $0
  StrCmp $0 1 0 done
  SetOutPath "$Parent"
  !define REMOVE_PREFIX ""
  !insertmacro RemovePayload
  !undef REMOVE_PREFIX
  Push "${OWNER_HASH}"
  Push "$CleanupRoot\${OWNER_FILE}"
  Call RemoveOwnedFile
  Push "$CleanupRoot\${UNINSTALL_EXE}"
  Call CheckPath
  Pop $0
  ${If} $0 == 1
    Delete "$CleanupRoot\${UNINSTALL_EXE}"
  ${EndIf}
  RMDir "$CleanupRoot"
  done:
FunctionEnd

; Recheck inside the setup lock, including after any wait for Lightroom.
; Only the outer setup can migrate a legacy installation with a recovery journal.
!macro RequireFreshTarget
  ${If} $FreshOnly == "1"
    StrCmp $Saved 0 0 unsafe
    System::Call 'kernel32::GetFileAttributesW(w "$Parent\HayFoto.lrplugin")i.r0 ?e'
    Pop $1
    StrCmp $0 -1 0 unsafe
    StrCmp $1 2 +2
    StrCmp $1 3 0 unsafe
  ${EndIf}
!macroend

Section "Preview Generator"
  SetOverwrite off
  Call CheckTarget
  StrCmp $Saved 2 unsafe
  !insertmacro RequireFreshTarget
  StrCpy $RegisteredPath ""
  ${If} $Isolated == 0
    ClearErrors
    EnumRegValue $0 HKCU "${UNINSTALL_KEY}" 0
    ${IfNot} ${Errors}
      ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner"
      StrCmp $0 "${OWNER_HASH}" 0 registry_conflict
      ReadRegStr $RegisteredPath HKCU "${UNINSTALL_KEY}" "InstallLocation"
      StrCmp $RegisteredPath $INSTDIR 0 registry_conflict
    ${EndIf}
  ${EndIf}

  Call WaitUntilReady
  StrCmp $ExitCode 0 0 cancel
  ; This is a verified migration. Only finish the user integration. Never swap twice.
  ${If} $CompleteOnly == 1
    !ifdef PORTABLE_UNINSTALL_HASH
      StrCmp $Saved 1 0 unsafe
      ${If} $Isolated == 0
        StrCmp $INSTDIR "${DEFAULT_PLUGIN_DIR}" 0 unsafe
      ${EndIf}
      Push "$INSTDIR\${UNINSTALL_EXE}"
      Call CheckPath
      Pop $0
      StrCmp $0 1 0 unsafe
      StrCpy $Stage "$INSTDIR"
      !insertmacro verifyFile "${UNINSTALL_EXE}" "${PORTABLE_UNINSTALL_HASH}"
      !insertmacro verifyFile "ExportPresets\${PRESET_FILE}" "${PRESET_HASH}"
      ${If} $Isolated == 0
      ${AndIf} $RegisteredPath == ""
        !insertmacro WriteUninstallEntry
        IfErrors registry_conflict
      ${EndIf}
      ; Reuse preset conflict reporting. Never roll back an already verified migration.
      StrCpy $FreshOnly 1
      Call InstallPreset
      SetErrorLevel $ExitCode
      Goto done
    !else
      Goto unsafe
    !endif
  ${EndIf}
  System::Call 'kernel32::GetCurrentProcessId()i.r0'
  System::Call 'kernel32::GetTickCount()i.r1'
  StrCpy $Stage "$Parent\PreviewGenerator-$0-$1.pending"
  StrCpy $Backup "$Parent\PreviewGenerator-$0-$1.previous"
  IfFileExists "$Stage\*.*" unsafe
  IfFileExists "$Backup\*.*" unsafe
  ClearErrors
  CreateDirectory "$Parent"
  IfErrors failed
  System::Call 'kernel32::CreateDirectoryW(w "$Stage",p 0)i.r0'
  StrCmp $0 "0" failed
  Push "$Stage"
  Call CheckPath
  Pop $0
  StrCmp $0 1 0 unsafe
  StrCpy $CleanupRoot "$Stage"
  ClearErrors
  !insertmacro InstallPayload
  IfErrors failed
  SetOutPath "$Parent"
  WriteUninstaller "$Stage\${UNINSTALL_EXE}"
  IfErrors failed
  Call WaitUntilReady
  StrCmp $ExitCode 0 0 cancel
  Call CheckTarget
  StrCmp $Saved 2 unsafe
  !insertmacro RequireFreshTarget
  ClearErrors
  ${If} $Saved == "1"
    Rename "$INSTDIR" "$Backup"
    IfErrors failed
  ${EndIf}
  Rename "$Stage" "$INSTDIR"
  IfErrors rollback
  StrCpy $CleanupRoot ""
  ${If} $Isolated == 0
    ${If} $RegisteredPath == ""
      !insertmacro WriteUninstallEntry
      IfErrors registry_new_failed
    ${ElseIf} $FreshOnly != "1"
      ClearErrors
      WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
      IfErrors registry_failed
    ${EndIf}
  ${EndIf}
  Call InstallPreset
  ${If} $FreshOnly == "1"
    StrCmp $ExitCode 13 fresh_preset_failed
    ${If} $Isolated == 0
    ${AndIf} $RegisteredPath != ""
      ; Leave the original registration intact until the preset has been handled.
      ClearErrors
      WriteRegStr HKCU "${UNINSTALL_KEY}" "DisplayVersion" "${VERSION}"
      IfErrors registry_failed
    ${EndIf}
  ${EndIf}
  SetErrorLevel $ExitCode
  Goto done
  fresh_preset_failed:
    Call WaitUntilReady
    StrCmp $ExitCode 0 0 fresh_preset_retained
    Call CheckTarget
    StrCmp $Saved 1 0 unsafe
    ClearErrors
    Rename "$INSTDIR" "$Stage"
    IfErrors fresh_preset_retained
    StrCpy $CleanupRoot "$Stage"
    ${If} $Isolated == 0
    ${AndIf} $RegisteredPath == ""
      ; Remove only the new entry, after confirming that it is still ours.
      ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner"
      ReadRegStr $1 HKCU "${UNINSTALL_KEY}" "InstallLocation"
      ReadRegStr $2 HKCU "${UNINSTALL_KEY}" "DisplayVersion"
      ${If} $0 == "${OWNER_HASH}"
      ${AndIf} $1 == $INSTDIR
      ${AndIf} $2 == "${VERSION}"
        ClearErrors
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "DisplayName"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "DisplayVersion"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "InstallLocation"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "UninstallString"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "DisplayIcon"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "NoModify"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "NoRepair"
        DeleteRegValue HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner"
        IfErrors fresh_preset_restore
        DeleteRegKey /ifempty HKCU "${UNINSTALL_KEY}"
      ${EndIf}
    ${EndIf}
    StrCpy $ExitCode 13
    Goto stop
  fresh_preset_restore:
    ; Keep the current files when removing their registration was unsuccessful.
    StrCpy $CleanupRoot ""
    ClearErrors
    Rename "$Stage" "$INSTDIR"
    IfErrors restore
    !insertmacro WriteUninstallEntry
  fresh_preset_retained:
    StrCpy $ExitCode 14
    Goto stop
  registry_new_failed:
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
  registry_failed:
    MessageBox MB_OK|MB_ICONSTOP "$(RegistryWrite)" /SD IDOK
    StrCpy $ExitCode 9
    ClearErrors
    Rename "$INSTDIR" "$Stage"
    IfErrors stop
    StrCpy $CleanupRoot "$Stage"
    Goto restore_previous
  rollback:
    MessageBox MB_OK|MB_ICONSTOP "$(Failed)" /SD IDOK
    StrCpy $ExitCode 3
  restore_previous:
    ${If} $Saved == "1"
      ClearErrors
      Rename "$Backup" "$INSTDIR"
      IfErrors restore
    ${EndIf}
    Goto stop
  restore:
    MessageBox MB_OK|MB_ICONSTOP "$(Restore)" /SD IDOK
    StrCpy $ExitCode 5
    Goto stop
  registry_conflict:
    MessageBox MB_OK|MB_ICONSTOP "$(RegistryConflict)" /SD IDOK
    StrCpy $ExitCode 9
    Goto stop
  unsafe:
    MessageBox MB_OK|MB_ICONSTOP "$(Unsafe)" /SD IDOK
    StrCpy $ExitCode 2
    Goto stop
  failed:
    MessageBox MB_OK|MB_ICONSTOP "$(Failed)" /SD IDOK
    StrCpy $ExitCode 3
    Goto stop
  cancel:
  stop:
    Call CleanStage
    SetErrorLevel $ExitCode
    Quit
  done:
SectionEnd

Section "Uninstall"
  Call un.WaitUntilReady
  ${If} $ExitCode != 0
    SetErrorLevel $ExitCode
    Quit
  ${EndIf}
  Call un.CheckTarget
  StrCmp $Saved 1 0 unsafe
  ${If} $Isolated == 0
    ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "PreviewGeneratorOwner"
    StrCmp $0 "${OWNER_HASH}" 0 unsafe
    ReadRegStr $0 HKCU "${UNINSTALL_KEY}" "InstallLocation"
    StrCmp $0 $INSTDIR 0 unsafe
  ${EndIf}
  Push "$INSTDIR\${UNINSTALL_EXE}"
  Call un.CheckPath
  Pop $0
  StrCmp $0 1 0 unsafe
  Push "SHA2-256"
  Push "$EXEPATH"
  StdUtils::HashFile /NOUNLOAD
  Pop $UninstallerHash
  StrLen $0 $UninstallerHash
  IntCmp $0 64 +1 unsafe unsafe
  Push "SHA2-256"
  Push "$INSTDIR\${UNINSTALL_EXE}"
  StdUtils::HashFile /NOUNLOAD
  Pop $0
  StrCmp $0 $UninstallerHash 0 unsafe

  StrCpy $CleanupRoot "$INSTDIR"
  StrCpy $CleanupFailed 0
  Call un.RemovePreset
  StrCmp $CleanupFailed 0 +4
    MessageBox MB_OK|MB_ICONSTOP "$(PresetUninstall)" /SD IDOK
    SetErrorLevel 8
    Quit
  !define REMOVE_PREFIX "un."
  !insertmacro RemovePayload
  !undef REMOVE_PREFIX
  StrCmp $CleanupFailed 0 0 failed

  ; Remove the executable while its marker and registration still support retry.
  ; NSIS runs from a temporary copy, which can restore the executable if needed.
  System::Call 'kernel32::DeleteFileW(w "$INSTDIR\${UNINSTALL_EXE}") i.r0'
  StrCmp $0 0 failed
  ${If} $Isolated == 0
    ClearErrors
    DeleteRegKey HKCU "${UNINSTALL_KEY}"
    IfErrors restore_entry
  ${EndIf}
  ClearErrors
  Delete "$INSTDIR\${OWNER_FILE}"
  IfErrors restore_entry
  SetOutPath "$Parent"
  RMDir "$INSTDIR"
  SetAutoClose true
  SetErrorLevel 0
  Goto done
  restore_entry:
    ${If} $Isolated == 0
      !insertmacro WriteUninstallEntry
    ${EndIf}
    System::Call 'kernel32::CopyFileW(w "$EXEPATH", w "$INSTDIR\${UNINSTALL_EXE}", i 1)i.r0'
    StrCmp $0 0 restore_failed
  failed:
    MessageBox MB_OK|MB_ICONSTOP "$(UninstallFailed)" /SD IDOK
    SetErrorLevel 8
    Quit
  restore_failed:
    MessageBox MB_OK|MB_ICONSTOP "$(UninstallRestore)" /SD IDOK
    SetErrorLevel 12
    Quit
  unsafe:
    MessageBox MB_OK|MB_ICONSTOP "$(UninstallLocation)" /SD IDOK
    SetErrorLevel 2
    Quit
  done:
SectionEnd
