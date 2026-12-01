; Инсталлятор «Системного виджета» (Inno Setup 6).
; Собирается скриптом build.cmd после сборки app в Release; версия передаётся из SystemWidget.csproj.

#define AppName "Системный виджет"
#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#define AppExe "SystemWidget.exe"
#define BuildDir "..\app\bin\Release\net48"

[Setup]
AppId={{3C8E5A71-9B2D-4F6E-A1C4-7D2E9F0B5A13}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=BD
VersionInfoVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\SystemWidget
DisableProgramGroupPage=yes
DisableDirPage=auto
; Установка для текущего пользователя, без прав администратора
PrivilegesRequired=lowest
OutputDir=..\artifacts\installer
OutputBaseFilename=SystemWidget-Setup-{#AppVersion}
SetupIconFile=..\logo.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; Работающий виджет закрывается перед обновлением файлов
CloseApplications=force
RestartApplications=no

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать значок на рабочем столе"; GroupDescription: "Дополнительно:"
Name: "autostart"; Description: "Запускать вместе с Windows"; GroupDescription: "Дополнительно:"; Flags: unchecked

[Files]
Source: "{#BuildDir}\{#AppExe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#BuildDir}\{#AppExe}.config"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; То же значение, что ставит флажок «Запускать вместе с Windows» в настройках программы
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "SystemWidget"; ValueData: """{app}\{#AppExe}"""; Tasks: autostart; Flags: uninsdeletevalue

[Run]
Filename: "{app}\{#AppExe}"; Description: "Запустить {#AppName}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; Закрыть работающий виджет, иначе его файл не удалится
Filename: "{sys}\taskkill.exe"; Parameters: "/IM {#AppExe} /F"; Flags: runhidden; RunOnceId: "StopWidget"

; Настройки и учёт трафика (%LOCALAPPDATA%\SystemWidget) при удалении сохраняются,
; чтобы после повторной установки ничего не пришлось настраивать заново.

[Code]
// Автозапуск мог включить и сам пользователь в настройках программы — убираем его при удалении в любом случае.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then
    RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'SystemWidget');
end;
