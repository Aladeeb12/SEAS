#define MyAppName "SEAS OMR"
#define MyAppPublisher "SEAS OMR"
#ifndef MyAppVersion
  #define MyAppVersion "4.0.1"
#endif

[Setup]
; Preserve the legacy Inno Setup identity. Older installers that omitted AppId
; inherit AppName as their AppId; AppName has remained "SEAS OMR". A new GUID
; here would create a second uninstall identity instead of upgrading that install.
AppId=SEAS OMR
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\SEAS OMR
DefaultGroupName=SEAS OMR
DisableProgramGroupPage=yes
DisableDirPage=yes
UsePreviousAppDir=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
Uninstallable=yes
UninstallDisplayName=SEAS OMR
UninstallDisplayIcon={app}\seas_mobile.exe
OutputDir=..\..\..\dist\windows
OutputBaseFilename=SEAS-OMR-Setup-{#MyAppVersion}
SetupLogging=yes
CloseApplications=yes
RestartApplications=no
RestartIfNeededByRun=no
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription=SEAS OMR Windows Installer
VersionInfoProductName=SEAS OMR
VersionInfoProductVersion={#MyAppVersion}
VersionInfoVersion={#MyAppVersion}.0

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional icons:"; Flags: unchecked

[Files]
; Only application binaries are installed. The Drift database, user preferences,
; outbox and attachments are stored outside {app} and are never deleted here.
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\SEAS OMR"; Filename: "{app}\seas_mobile.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\SEAS OMR"; Filename: "{app}\seas_mobile.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\seas_mobile.exe"; Description: "Launch SEAS OMR"; WorkingDir: "{app}"; Flags: postinstall nowait skipifsilent
